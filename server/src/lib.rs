pub mod api;
pub mod auth;
pub mod db;
pub mod storage;

use std::{path::Path, sync::Arc};

use anyhow::Result;
use axum::Router;

use crate::{auth::AuthConfig, db::Database, storage::BlobStore};

pub const DEFAULT_APK_URL: &str =
    "https://github.com/its-ash/upload.itsash.in/releases/latest/download/secure.apk";

pub struct AppState {
    pub auth: AuthConfig,
    pub db: Database,
    pub store: BlobStore,
    pub apk_url: String,
}

pub fn create_app(data_dir: &Path, token: &str) -> Result<Router> {
    let apk_url = std::env::var("SECURE_APK_URL")
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| DEFAULT_APK_URL.to_owned());
    create_app_with_apk(data_dir, token, apk_url)
}

pub fn create_app_with_apk(data_dir: &Path, token: &str, apk_url: String) -> Result<Router> {
    std::fs::create_dir_all(data_dir)?;
    let db = Database::open(&data_dir.join("index.db"))?;
    let store = BlobStore::new(data_dir.to_path_buf())?;
    let auth = AuthConfig::new(token);

    let state = Arc::new(AppState {
        auth,
        db,
        store,
        apk_url,
    });
    Ok(api::build_router(state))
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{
        body::Body,
        http::{Request, StatusCode, header},
    };
    use http_body_util::BodyExt;
    use sha2::{Digest, Sha256};
    use tower::ServiceExt;

    use crate::auth::AuthConfig;

    #[tokio::test]
    async fn multi_device_dedup_and_delete_gc() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let token = "test-secret-token-ash-123";
        let app = create_app(dir.path(), token)?;

        // Minimal 1x1 PNG bytes
        let png_bytes: &[u8] = &[
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
            0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00,
            0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54, 0x08,
            0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
            0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ];
        let hash = hex::encode(Sha256::digest(png_bytes));

        // 1. Phone 1 checks batch -> missing
        let check_body = serde_json::json!({
            "device_id": "phone-1",
            "device_name": "Phone One",
            "model": "Pixel 8",
            "android_version": "15",
            "items": [{
                "sha256": hash,
                "file_name": "IMG_0001.png",
                "bucket_name": "Camera",
                "relative_path": "DCIM/Camera/",
                "mime_type": "image/png",
                "size_bytes": png_bytes.len(),
                "taken_at": 1766970000000_i64
            }]
        });
        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/check")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(check_body.to_string()))?,
            )
            .await?;
        assert_eq!(res.status(), StatusCode::OK);
        let json: serde_json::Value =
            serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;
        assert_eq!(json["missing"].as_array().map(Vec::len), Some(1));

        // 2. Phone 1 uploads photo
        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("PUT")
                    .uri(format!("/api/v1/photos/{hash}"))
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .header("x-device-id", "phone-1")
                    .header("x-device-name", "Phone One")
                    .header("x-device-model", "Pixel 8")
                    .header("x-android-version", "15")
                    .header("x-file-name", "IMG_0001.png")
                    .header("x-bucket-name", "Camera")
                    .header("x-mime-type", "image/png")
                    .header("x-taken-at", "1766970000000")
                    .body(Body::from(png_bytes.to_vec()))?,
            )
            .await?;
        assert_eq!(res.status(), StatusCode::CREATED);

        // 3. Phone 2 checks the SAME photo -> linked immediately without re-upload!
        let check_p2 = serde_json::json!({
            "device_id": "phone-2",
            "device_name": "Phone Two",
            "model": "Motorola Edge 30",
            "android_version": "14",
            "items": [{
                "sha256": hash,
                "file_name": "WA_0001.png",
                "bucket_name": "WhatsApp Images",
                "relative_path": "Android/media/WhatsApp/",
                "mime_type": "image/png",
                "size_bytes": png_bytes.len(),
                "taken_at": 1766970500000_i64
            }]
        });
        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/check")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(check_p2.to_string()))?,
            )
            .await?;
        assert_eq!(res.status(), StatusCode::OK);
        let json: serde_json::Value =
            serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;
        assert_eq!(json["missing"].as_array().map(Vec::len), Some(0));
        assert_eq!(json["linked"].as_u64(), Some(1));

        // 4. Overview shows 1 unique blob, 2 logical photos across 2 mobiles
        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("GET")
                    .uri("/api/v1/admin/overview")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .body(Body::empty())?,
            )
            .await?;
        let ov: serde_json::Value =
            serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;
        assert_eq!(ov["unique_blobs"].as_i64(), Some(1));
        assert_eq!(ov["logical_photos"].as_i64(), Some(2));
        assert_eq!(ov["devices"].as_array().map(Vec::len), Some(2));

        // 5. Delete from Phone 1 -> blob still kept for Phone 2; Phone 1 tombstone blocks re-upload
        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/admin/devices/phone-1/delete-photos")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(
                        serde_json::json!({ "sha256s": [hash], "allow_reupload": false }).to_string(),
                    ))?,
            )
            .await?;
        let del1: serde_json::Value =
            serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;
        assert_eq!(del1["purged_blobs"].as_u64(), Some(0));

        // Phone 1 nightly check again -> skipped due to tombstone!
        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/check")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(check_body.to_string()))?,
            )
            .await?;
        let recheck: serde_json::Value =
            serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;
        assert_eq!(recheck["missing"].as_array().map(Vec::len), Some(0));
        assert_eq!(recheck["skipped"].as_u64(), Some(1));

        // 6. Delete from Phone 2 -> zero active refs remain -> disk blob is garbage collected!
        let res = app
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/admin/devices/phone-2/delete-photos")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(
                        serde_json::json!({ "sha256s": [hash], "allow_reupload": false }).to_string(),
                    ))?,
            )
            .await?;
        let del2: serde_json::Value =
            serde_json::from_slice(&res.into_body().collect().await?.to_bytes())?;
        assert_eq!(del2["purged_blobs"].as_u64(), Some(1));

        Ok(())
    }

    #[tokio::test]
    async fn phone_upload_token_gates_phone_endpoints_only() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let admin = "operator-admin-token";
        let app = create_app(dir.path(), admin)?;
        let phone = AuthConfig::new(admin).upload_token();
        assert_ne!(phone, admin);

        // Phone token passes the phone endpoints…
        for (method, uri) in [
            ("POST", "/api/v1/check"),
            ("PUT", "/api/v1/photos/<hash>"),
        ] {
            let res = app
                .clone()
                .oneshot(
                    Request::builder()
                        .method(method)
                        .uri(uri.replace("<hash>", &"0".repeat(64)))
                        .header(header::AUTHORIZATION, format!("Bearer {phone}"))
                        .body(Body::empty())?,
                )
                .await?;
            // check fails on empty body with 400/422, not 401: auth passed.
            assert_ne!(res.status(), StatusCode::UNAUTHORIZED, "{method} {uri}");
        }

        // …but cannot open the console or admin overview.
        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/admin/overview")
                    .header(header::AUTHORIZATION, format!("Bearer {phone}"))
                    .body(Body::empty())?,
            )
            .await?;
        assert_eq!(res.status(), StatusCode::UNAUTHORIZED);

        let res = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/auth/login")
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(
                        serde_json::json!({ "token": phone }).to_string(),
                    ))?,
            )
            .await?;
        assert_eq!(res.status(), StatusCode::UNAUTHORIZED);

        // Admin token still works everywhere (back-compat).
        let res = app
            .oneshot(
                Request::builder()
                    .uri("/api/v1/admin/overview")
                    .header(header::AUTHORIZATION, format!("Bearer {admin}"))
                    .body(Body::empty())?,
            )
            .await?;
        assert_ne!(res.status(), StatusCode::UNAUTHORIZED);
        Ok(())
    }
}
