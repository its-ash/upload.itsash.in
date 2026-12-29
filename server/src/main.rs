use std::path::PathBuf;

use anyhow::{Context, Result, bail};
use secure_server::create_app;
use secure_server::auth::AuthConfig;
use tokio::net::TcpListener;
use tower_http::trace::TraceLayer;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| EnvFilter::new("secure_server=info,tower_http=info")),
        )
        .init();

    let token = std::env::var("SECURE_TOKEN")
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());

    let Some(token) = token else {
        bail!(
            "SECURE_TOKEN environment variable is required (set a strong token of at least 16 characters)"
        );
    };
    if token.len() < 8 {
        bail!("SECURE_TOKEN must be at least 8 characters long");
    }

    let bind_addr =
        std::env::var("SECURE_BIND").unwrap_or_else(|_| "0.0.0.0:9680".to_owned());
    let data_dir = PathBuf::from(
        std::env::var("SECURE_DATA_DIR").unwrap_or_else(|_| "./data".to_owned()),
    );

    let app = create_app(&data_dir, &token)?.layer(TraceLayer::new_for_http());
    let listener = TcpListener::bind(&bind_addr)
        .await
        .with_context(|| format!("failed to bind {bind_addr}"))?;

    // The phone token is the app's public upload-only constant, mirrored in
    // BackupEngine.kt; the operator's SECURE_TOKEN stays private.
    let phone_token = AuthConfig::new(&token).upload_token();

    tracing::info!(
        "Secure server listening on http://{} (data_dir: {})",
        listener.local_addr()?,
        data_dir.display()
    );
    tracing::info!("Phone upload token: {phone_token}");

    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await
        .context("server error")?;

    Ok(())
}

async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };

    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sig) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            sig.recv().await;
        }
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        () = ctrl_c => {},
        () = terminate => {},
    }
    tracing::info!("Shutdown signal received, stopping Secure server");
}
