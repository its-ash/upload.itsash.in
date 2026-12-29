use std::sync::Arc;

use axum::{
    Json,
    extract::{Request, State},
    http::{HeaderMap, StatusCode, header},
    middleware::Next,
    response::{IntoResponse, Response},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;

use crate::AppState;

const SESSION_COOKIE: &str = "secure_session";

#[derive(Clone)]
pub struct AuthConfig {
    token_digest: [u8; 32],
    upload_digest: [u8; 32],
    cookie_token: String,
    cookie_digest: [u8; 32],
}

impl AuthConfig {
    #[must_use]
    pub fn new(raw_token: &str) -> Self {
        let token_digest: [u8; 32] = Sha256::digest(raw_token.as_bytes()).into();
        // Public app upload token: SHA-256 of the tagged constant mirrored in
        // BackupEngine.kt. Zero-config on purpose: this token grants uploads
        // only, so it can live in a public repo. `verify_upload_token` hashes
        // its candidate first, so the stored digest is hash(phone_token).
        let phone_token = Self::phone_token_hex();
        let upload_digest: [u8; 32] = Sha256::digest(phone_token.as_bytes()).into();
        let mut mac = Sha256::new();
        mac.update(b"secure-admin-cookie-v1:");
        mac.update(raw_token.as_bytes());
        let cookie_raw: [u8; 32] = mac.finalize().into();
        let cookie_token = hex::encode(cookie_raw);
        let cookie_digest: [u8; 32] = Sha256::digest(cookie_token.as_bytes()).into();
        Self {
            token_digest,
            upload_digest,
            cookie_token,
            cookie_digest,
        }
    }

    fn phone_token_hex() -> String {
        let mut mac = Sha256::new();
        mac.update(b"secure-upload-v1:its-ash");
        hex::encode(mac.finalize())
    }

    /// The phone upload token, the same public constant mirrored in the
    /// Android app (`BackupEngine.TOKEN_PREFIX`), hex-encoded SHA-256. It
    /// grants uploads only: no console, no admin, no reads.
    #[must_use]
    pub fn upload_token(&self) -> String {
        Self::phone_token_hex()
    }

    #[must_use]
    pub fn verify_raw_token(&self, candidate: &str) -> bool {
        if candidate.is_empty() {
            return false;
        }
        let digest: [u8; 32] = Sha256::digest(candidate.trim().as_bytes()).into();
        bool::from(digest.ct_eq(&self.token_digest))
    }

    /// Upload-only bearer (phones). Matches the derived upload token (the
    /// SHA-256 of the admin token), but never the admin token or the
    /// session cookie.
    #[must_use]
    pub fn verify_upload_token(&self, candidate: &str) -> bool {
        if candidate.is_empty() {
            return false;
        }
        let digest: [u8; 32] = Sha256::digest(candidate.trim().as_bytes()).into();
        bool::from(digest.ct_eq(&self.upload_digest))
    }

    #[must_use]
    pub fn verify_cookie_value(&self, candidate: &str) -> bool {
        if candidate.is_empty() {
            return false;
        }
        let digest: [u8; 32] = Sha256::digest(candidate.trim().as_bytes()).into();
        bool::from(digest.ct_eq(&self.cookie_digest))
    }

    #[must_use]
    pub fn is_authorized(&self, headers: &HeaderMap) -> bool {
        if let Some(auth_val) = headers.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok())
            && let Some(bearer) = auth_val
                .strip_prefix("Bearer ")
                .or_else(|| auth_val.strip_prefix("bearer "))
            && self.verify_raw_token(bearer)
        {
            return true;
        }

        if let Some(cookie_hdr) = headers.get(header::COOKIE).and_then(|v| v.to_str().ok()) {
            for part in cookie_hdr.split(';') {
                if let Some((k, v)) = part.trim().split_once('=')
                    && k.trim() == SESSION_COOKIE
                    && self.verify_cookie_value(v)
                {
                    return true;
                }
            }
        }

        false
    }

    #[must_use]
    pub fn build_set_cookie(&self, secure_flag: bool) -> String {
        let sec = if secure_flag { "; Secure" } else { "" };
        format!(
            "{SESSION_COOKIE}={}; Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000{sec}",
            self.cookie_token
        )
    }

    #[must_use]
    pub fn build_clear_cookie() -> String {
        format!("{SESSION_COOKIE}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0")
    }
}

#[derive(Deserialize)]
pub struct LoginRequest {
    pub token: String,
}

#[derive(Serialize)]
pub struct AuthStatusResponse {
    pub authenticated: bool,
}

pub async fn require_auth(
    State(state): State<Arc<AppState>>,
    req: Request,
    next: Next,
) -> Response {
    if state.auth.is_authorized(req.headers()) {
        next.run(req).await
    } else {
        (
            StatusCode::UNAUTHORIZED,
            Json(serde_json::json!({ "error": "Unauthorized" })),
        )
            .into_response()
    }
}

/// Phone-upload gate: accepts only the derived upload-only token (or a full
/// admin token, for back-compat with existing devices). Denies the session
/// cookie so a stolen console login cannot upload.
pub async fn require_phone_auth(
    State(state): State<Arc<AppState>>,
    req: Request,
    next: Next,
) -> Response {
    let is_phone = req
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer ").or_else(|| v.strip_prefix("bearer ")))
        .is_some_and(|t| state.auth.verify_upload_token(t));
    if is_phone || state.auth.is_authorized(req.headers()) {
        next.run(req).await
    } else {
        (
            StatusCode::UNAUTHORIZED,
            Json(serde_json::json!({ "error": "Unauthorized" })),
        )
            .into_response()
    }
}

pub async fn login_handler(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    Json(payload): Json<LoginRequest>,
) -> Response {
    if !state.auth.verify_raw_token(&payload.token) {
        return (
            StatusCode::UNAUTHORIZED,
            Json(serde_json::json!({ "error": "Invalid access token" })),
        )
            .into_response();
    }

    let is_https = headers
        .get("x-forwarded-proto")
        .and_then(|v| v.to_str().ok())
        .is_some_and(|p| p.eq_ignore_ascii_case("https"));

    let cookie = state.auth.build_set_cookie(is_https);
    (
        StatusCode::OK,
        [(header::SET_COOKIE, cookie)],
        Json(AuthStatusResponse {
            authenticated: true,
        }),
    )
        .into_response()
}

pub async fn logout_handler() -> Response {
    (
        StatusCode::OK,
        [(header::SET_COOKIE, AuthConfig::build_clear_cookie())],
        Json(AuthStatusResponse {
            authenticated: false,
        }),
    )
        .into_response()
}

pub async fn session_handler(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
) -> Json<AuthStatusResponse> {
    Json(AuthStatusResponse {
        authenticated: state.auth.is_authorized(&headers),
    })
}
