# Secure (`com.itsash.secure`)

Minimal silent nightly photo backup app + dedicated Rust multi-device backup server (`server/`).

## Architecture

- **Flutter UI (`lib/`)**: Uses `../theme` (`UiApp` light mode by default, `UiAppearanceSection`, `UiUpdateSection(storeId: 'secure')`). Prompts only for required permissions (`READ_MEDIA_IMAGES` / `READ_EXTERNAL_STORAGE` + `ACCESS_MEDIA_LOCATION`, unrestricted battery `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`) and server URL + access token.
- **Silent Kotlin Engine (`android/app/src/main/kotlin/com/itsash/secure/`)**:
  - `POST_NOTIFICATIONS` is intentionally omitted; zero notifications are ever posted.
  - `BackupScheduler` arms Doze-aware `AlarmManager.setAndAllowWhileIdle` for `nightHour` (default `02:00`) plus a persisted 24h `JobScheduler` fallback (`NightlyJobService`) and `BootReceiver`.
  - `SecurePrefs` encrypts the server token with an `AndroidKeyStore` AES-256-GCM key.
  - `SyncDb` (`secure_sync.db`) caches `(media_id, size_bytes, date_modified) -> sha256, server_synced` so unchanged photos are not re-hashed on subsequent nights.
  - `BackupEngine` queries all device images from `MediaStore`, calls `POST /api/v1/check` in batches of 150 to skip or cross-link already-stored hashes, and streams missing images via chunked `PUT /api/v1/photos/{sha256}`.
- **Dedicated Rust Server (`server/`)**:
  - Rust Edition 2024 (`axum`, `tokio`, `rusqlite` bundled WAL, `sha2`, `subtle`, `image`, `zip`).
  - Content-addressed `blobs` table (`data/blobs/ab/cd/<sha256>.<ext>`, `data/thumbs/...`) + per-mobile `device_photos` mapping with tombstones (`deleted_at`) so admin deletions free disk space when unreferenced without causing phones to re-upload deleted photos the next night.
  - Serves the embedded Google Material 3 Web Admin Console at `/` (`server/web/`) with constant-time token login (`HttpOnly; SameSite=Strict` session cookie).

## Commands

- `make test` — runs `flutter analyze`, `flutter test`, and `cargo test`.
- `make build` — builds `android-arm64` release APK.
- `make server-build` — builds `server/target/release/secure-server`.
