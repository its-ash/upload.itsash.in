use std::sync::Arc;

use axum::{
    Json, Router,
    body::Body,
    extract::{DefaultBodyLimit, Path, Query, State},
    http::{HeaderMap, StatusCode, header},
    middleware,
    response::{Html, IntoResponse, Redirect, Response},
    routing::{get, patch, post, put},
};
use serde::{Deserialize, Serialize};
use tokio_util::io::ReaderStream;

use crate::{
    AppState,
    auth::{
        login_handler, logout_handler, require_auth, require_phone_auth, session_handler,
    },
    db::{
        CheckItem, DeviceMeta, UploadedPhotoRecord, is_valid_sha256, sanitize_file_name,
        sanitize_mime,
    },
};

const INDEX_HTML: &str = include_str!("../web/index.html");
const STYLES_CSS: &str = include_str!("../web/styles.css");
const APP_JS: &str = include_str!("../web/app.js");
const FAVICON_SVG: &str = include_str!("../web/favicon.svg");

pub fn build_router(state: Arc<AppState>) -> Router {
    // Phone-facing endpoints: the derived upload-only token (or an admin
    // token) authenticates these; admin/UI endpoints stay behind require_auth.
    let phone = Router::new()
        .route("/api/v1/ping", post(ping_handler))
        .route("/api/v1/check", post(check_batch_handler))
        .route(
            "/api/v1/photos/{sha256}",
            put(upload_photo_handler).layer(DefaultBodyLimit::disable()),
        )
        .route_layer(middleware::from_fn_with_state(state.clone(), require_phone_auth));

    let protected = Router::new()
        .route("/api/v1/admin/overview", get(overview_handler))
        .route(
            "/api/v1/admin/devices/{device_id}",
            patch(rename_device_handler).delete(delete_device_handler),
        )
        .route(
            "/api/v1/admin/devices/{device_id}/photos",
            get(list_device_photos_handler),
        )
        .route(
            "/api/v1/admin/devices/{device_id}/delete-photos",
            post(delete_photos_handler),
        )
        .route(
            "/api/v1/admin/devices/{device_id}/download-zip",
            post(download_zip_handler),
        )
        .route("/api/v1/media/thumb/{sha256}", get(serve_thumb_handler))
        .route(
            "/api/v1/media/original/{sha256}",
            get(serve_original_handler),
        )
        .route_layer(middleware::from_fn_with_state(state.clone(), require_auth));

    Router::new()
        .route("/health", get(health_handler))
        .route("/", get(index_handler))
        .route("/download", get(apk_redirect_handler))
        .route("/secure.apk", get(apk_redirect_handler))
        .route("/styles.css", get(styles_handler))
        .route("/app.js", get(app_js_handler))
        .route("/favicon.svg", get(favicon_handler))
        .route("/api/v1/auth/login", post(login_handler))
        .route("/api/v1/auth/logout", post(logout_handler))
        .route("/api/v1/auth/session", get(session_handler))
        .merge(phone)
        .merge(protected)
        .layer(DefaultBodyLimit::max(8 * 1024 * 1024))
        .with_state(state)
}

async fn health_handler() -> Json<serde_json::Value> {
    Json(serde_json::json!({ "ok": true }))
}

async fn apk_redirect_handler(State(state): State<Arc<AppState>>) -> Redirect {
    Redirect::temporary(&state.apk_url)
}

async fn index_handler() -> impl IntoResponse {
    (
        [(header::CACHE_CONTROL, "no-cache")],
        Html(INDEX_HTML),
    )
}

async fn styles_handler() -> impl IntoResponse {
    (
        [
            (header::CONTENT_TYPE, "text/css; charset=utf-8"),
            (header::CACHE_CONTROL, "no-cache"),
        ],
        STYLES_CSS,
    )
}

async fn app_js_handler() -> impl IntoResponse {
    (
        [
            (header::CONTENT_TYPE, "application/javascript; charset=utf-8"),
            (header::CACHE_CONTROL, "no-cache"),
        ],
        APP_JS,
    )
}

async fn favicon_handler() -> impl IntoResponse {
    (
        [
            (header::CONTENT_TYPE, "image/svg+xml"),
            (header::CACHE_CONTROL, "public, max-age=86400"),
        ],
        FAVICON_SVG,
    )
}

#[derive(Serialize)]
struct PingResponse {
    ok: bool,
    device_photo_count: i64,
    device_bytes: i64,
}

async fn ping_handler(
    State(state): State<Arc<AppState>>,
    Json(dev): Json<DeviceMeta>,
) -> Result<Json<PingResponse>, ApiError> {
    validate_device_id(&dev.device_id)?;
    let (count, bytes) = state.db.ping_device(&dev)?;
    Ok(Json(PingResponse {
        ok: true,
        device_photo_count: count,
        device_bytes: bytes,
    }))
}

#[derive(Deserialize)]
struct CheckBatchRequest {
    device_id: String,
    #[serde(default)]
    device_name: String,
    #[serde(default)]
    model: String,
    #[serde(default)]
    android_version: String,
    items: Vec<CheckItem>,
}

async fn check_batch_handler(
    State(state): State<Arc<AppState>>,
    Json(req): Json<CheckBatchRequest>,
) -> Result<impl IntoResponse, ApiError> {
    validate_device_id(&req.device_id)?;
    if req.items.len() > 2000 {
        return Err(ApiError::bad_request("batch exceeds 2000 items"));
    }
    let dev = DeviceMeta {
        device_id: req.device_id,
        device_name: req.device_name,
        model: req.model,
        android_version: req.android_version,
    };
    let res = state.db.check_and_link_batch(&dev, &req.items)?;
    Ok(Json(res))
}

fn decode_header(headers: &HeaderMap, name: &str, fallback: &str) -> String {
    headers
        .get(name)
        .and_then(|v| v.to_str().ok())
        .map(|s| {
            urlencoding::decode(s)
                .map_or_else(|_| s.to_owned(), std::borrow::Cow::into_owned)
        })
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| fallback.to_owned())
}

async fn upload_photo_handler(
    State(state): State<Arc<AppState>>,
    Path(sha256): Path<String>,
    headers: HeaderMap,
    body: Body,
) -> Result<impl IntoResponse, ApiError> {
    let clean_hash = sha256.trim().to_ascii_lowercase();
    if !is_valid_sha256(&clean_hash) {
        return Err(ApiError::bad_request("invalid sha256 digest"));
    }

    let device_id = decode_header(&headers, "x-device-id", "");
    validate_device_id(&device_id)?;

    let device_name = decode_header(&headers, "x-device-name", "");
    let model = decode_header(&headers, "x-device-model", "Android");
    let android_version = decode_header(&headers, "x-android-version", "");
    let file_name = sanitize_file_name(&decode_header(&headers, "x-file-name", "photo.jpg"));
    let bucket_name = decode_header(&headers, "x-bucket-name", "Photos");
    let relative_path = decode_header(&headers, "x-relative-path", "");
    let mime_type = sanitize_mime(&decode_header(
        &headers,
        "x-mime-type",
        headers
            .get(header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .unwrap_or("image/jpeg"),
    ));
    let taken_at: i64 = headers
        .get("x-taken-at")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(0);

    let saved = match state
        .store
        .receive_and_verify(&clean_hash, &file_name, &mime_type, body.into_data_stream())
        .await?
    {
        Ok(info) => info,
        Err(msg) => return Err(ApiError::bad_request(&msg)),
    };

    let rec = UploadedPhotoRecord {
        device: DeviceMeta {
            device_id,
            device_name,
            model,
            android_version,
        },
        sha256: clean_hash.clone(),
        ext: saved.ext,
        file_name,
        bucket_name,
        relative_path,
        mime_type,
        size_bytes: saved.size_bytes,
        width: saved.width,
        height: saved.height,
        has_thumb: saved.has_thumb,
        taken_at,
    };

    state.db.record_uploaded_photo(&rec)?;

    Ok((
        StatusCode::CREATED,
        Json(serde_json::json!({
            "ok": true,
            "sha256": clean_hash,
            "size_bytes": saved.size_bytes,
        })),
    ))
}

async fn overview_handler(
    State(state): State<Arc<AppState>>,
) -> Result<impl IntoResponse, ApiError> {
    let overview = state.db.get_overview()?;
    Ok(Json(overview))
}

#[derive(Deserialize)]
struct RenameDeviceRequest {
    name: String,
}

async fn rename_device_handler(
    State(state): State<Arc<AppState>>,
    Path(device_id): Path<String>,
    Json(req): Json<RenameDeviceRequest>,
) -> Result<impl IntoResponse, ApiError> {
    if req.name.trim().is_empty() || req.name.trim().len() > 80 {
        return Err(ApiError::bad_request("name must be 1..80 characters"));
    }
    let found = state.db.rename_device(&device_id, &req.name)?;
    if !found {
        return Err(ApiError::not_found("device not found"));
    }
    Ok(Json(serde_json::json!({ "ok": true })))
}

async fn delete_device_handler(
    State(state): State<Arc<AppState>>,
    Path(device_id): Path<String>,
) -> Result<impl IntoResponse, ApiError> {
    let (deleted, orphans) = state.db.delete_device(&device_id)?;
    if !deleted {
        return Err(ApiError::not_found("device not found"));
    }
    state.store.purge_orphans(&orphans).await;
    Ok(Json(serde_json::json!({
        "ok": true,
        "purged_blobs": orphans.len(),
    })))
}

#[derive(Deserialize)]
struct ListPhotosQuery {
    bucket: Option<String>,
    q: Option<String>,
    cursor: Option<String>,
    limit: Option<usize>,
}

async fn list_device_photos_handler(
    State(state): State<Arc<AppState>>,
    Path(device_id): Path<String>,
    Query(query): Query<ListPhotosQuery>,
) -> Result<impl IntoResponse, ApiError> {
    let parsed_cursor = query.cursor.as_deref().and_then(|c| {
        let (ts_str, id_str) = c.split_once(':')?;
        Some((ts_str.parse::<i64>().ok()?, id_str.parse::<i64>().ok()?))
    });
    let limit = query.limit.unwrap_or(120);
    let Some(page) = state.db.list_device_photos(
        &device_id,
        query.bucket.as_deref(),
        query.q.as_deref(),
        parsed_cursor,
        limit,
    )?
    else {
        return Err(ApiError::not_found("device not found"));
    };
    Ok(Json(page))
}

#[derive(Deserialize)]
struct DeletePhotosRequest {
    sha256s: Vec<String>,
    #[serde(default)]
    allow_reupload: bool,
}

async fn delete_photos_handler(
    State(state): State<Arc<AppState>>,
    Path(device_id): Path<String>,
    Json(req): Json<DeletePhotosRequest>,
) -> Result<impl IntoResponse, ApiError> {
    if req.sha256s.is_empty() {
        return Err(ApiError::bad_request("no photo hashes provided"));
    }
    let (deleted_count, orphans) =
        state
            .db
            .delete_device_photos(&device_id, &req.sha256s, req.allow_reupload)?;
    state.store.purge_orphans(&orphans).await;
    Ok(Json(serde_json::json!({
        "ok": true,
        "deleted": deleted_count,
        "purged_blobs": orphans.len(),
    })))
}

#[derive(Deserialize)]
struct DownloadZipRequest {
    sha256s: Option<Vec<String>>,
    bucket: Option<String>,
}

async fn download_zip_handler(
    State(state): State<Arc<AppState>>,
    Path(device_id): Path<String>,
    Json(req): Json<DownloadZipRequest>,
) -> Result<Response, ApiError> {
    let Some((dev_name, photos)) = state.db.list_photos_for_archive(
        &device_id,
        req.sha256s.as_deref(),
        req.bucket.as_deref(),
    )?
    else {
        return Err(ApiError::not_found("device not found"));
    };

    if photos.is_empty() {
        return Err(ApiError::bad_request("no photos to archive"));
    }

    let zip_path = state.store.build_zip_file(photos).await?;
    let file = tokio::fs::File::open(&zip_path).await.map_err(|e| {
        ApiError::internal(format!("failed opening generated zip: {e}"))
    })?;
    let meta = file.metadata().await.ok();
    // Unlink immediately on Unix: open descriptor streams cleanly and frees blocks on close.
    let _ = tokio::fs::remove_file(&zip_path).await;

    let safe_slug: String = dev_name
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c.to_ascii_lowercase() } else { '-' })
        .collect::<String>()
        .trim_matches('-')
        .to_owned();
    let archive_name = if safe_slug.is_empty() {
        "secure-backup.zip".to_owned()
    } else {
        format!("{safe_slug}-backup.zip")
    };

    let mut builder = Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/zip")
        .header(
            header::CONTENT_DISPOSITION,
            format!("attachment; filename=\"{archive_name}\""),
        );
    if let Some(m) = meta {
        builder = builder.header(header::CONTENT_LENGTH, m.len());
    }

    builder
        .body(Body::from_stream(ReaderStream::new(file)))
        .map_err(|e| ApiError::internal(e.to_string()))
}

async fn serve_thumb_handler(
    State(state): State<Arc<AppState>>,
    Path(sha256): Path<String>,
) -> Result<Response, ApiError> {
    let clean = sha256.trim().to_ascii_lowercase();
    if !is_valid_sha256(&clean) {
        return Err(ApiError::bad_request("invalid sha256"));
    }
    let Some(blob) = state.db.get_blob(&clean)? else {
        return Err(ApiError::not_found("photo not found"));
    };

    let (disk_path, content_type) = if blob.has_thumb {
        (state.store.thumb_path(&clean), "image/jpeg".to_owned())
    } else {
        (
            state.store.blob_path(&clean, &blob.ext),
            blob.mime_type.clone(),
        )
    };

    stream_file_response(&disk_path, &content_type, None, true).await
}

#[derive(Deserialize)]
struct MediaQuery {
    download: Option<u8>,
    name: Option<String>,
}

async fn serve_original_handler(
    State(state): State<Arc<AppState>>,
    Path(sha256): Path<String>,
    Query(query): Query<MediaQuery>,
) -> Result<Response, ApiError> {
    let clean = sha256.trim().to_ascii_lowercase();
    if !is_valid_sha256(&clean) {
        return Err(ApiError::bad_request("invalid sha256"));
    }
    let Some(blob) = state.db.get_blob(&clean)? else {
        return Err(ApiError::not_found("photo not found"));
    };

    let disk_path = state.store.blob_path(&clean, &blob.ext);
    let download_name = if query.download == Some(1) {
        Some(sanitize_file_name(
            query
                .name
                .as_deref()
                .unwrap_or(&format!("{}.{}", &clean[0..12], blob.ext)),
        ))
    } else {
        None
    };

    stream_file_response(&disk_path, &blob.mime_type, download_name.as_deref(), true).await
}

async fn stream_file_response(
    path: &std::path::Path,
    content_type: &str,
    attachment_name: Option<&str>,
    immutable_cache: bool,
) -> Result<Response, ApiError> {
    let file = tokio::fs::File::open(path)
        .await
        .map_err(|_| ApiError::not_found("file missing on disk"))?;
    let len = file.metadata().await.ok().map(|m| m.len());

    let mut builder = Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, content_type);

    if immutable_cache {
        builder = builder.header(header::CACHE_CONTROL, "private, max-age=31536000, immutable");
    }
    if let Some(size) = len {
        builder = builder.header(header::CONTENT_LENGTH, size);
    }
    if let Some(name) = attachment_name {
        builder = builder.header(
            header::CONTENT_DISPOSITION,
            format!("attachment; filename=\"{name}\""),
        );
    }

    builder
        .body(Body::from_stream(ReaderStream::new(file)))
        .map_err(|e| ApiError::internal(e.to_string()))
}

fn validate_device_id(id: &str) -> Result<(), ApiError> {
    let trimmed = id.trim();
    if trimmed.len() < 4 || trimmed.len() > 128 {
        return Err(ApiError::bad_request("device_id must be 4..128 characters"));
    }
    if !trimmed
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
    {
        return Err(ApiError::bad_request("device_id contains invalid characters"));
    }
    Ok(())
}

pub struct ApiError {
    status: StatusCode,
    message: String,
}

impl ApiError {
    #[must_use]
    pub fn bad_request(msg: &str) -> Self {
        Self {
            status: StatusCode::BAD_REQUEST,
            message: msg.to_owned(),
        }
    }

    #[must_use]
    pub fn not_found(msg: &str) -> Self {
        Self {
            status: StatusCode::NOT_FOUND,
            message: msg.to_owned(),
        }
    }

    #[must_use]
    pub fn internal(msg: String) -> Self {
        Self {
            status: StatusCode::INTERNAL_SERVER_ERROR,
            message: msg,
        }
    }
}

impl From<anyhow::Error> for ApiError {
    fn from(err: anyhow::Error) -> Self {
        tracing::error!("internal server error: {err:#}");
        Self {
            status: StatusCode::INTERNAL_SERVER_ERROR,
            message: "Internal server error".to_owned(),
        }
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (
            self.status,
            Json(serde_json::json!({ "error": self.message })),
        )
            .into_response()
    }
}
