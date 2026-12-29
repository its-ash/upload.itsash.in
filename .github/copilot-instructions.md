# Secure (`com.itsash.secure`)

Silent nightly photo backup + on-device hidden/deleted media scanner, paired with a dedicated Rust multi-device backup server (`server/`). Zero configuration for the user: no token field, no server URL field, no settings screen.

## Architecture

- **Flutter UI (`lib/`)**: `UiApp` with `themeMode: ThemeMode.system` (auto) and the phone's default (medium) text size; no appearance controls anywhere. Setup is one screen: allow two permissions + type a name. After setup the home page is a full-bleed Google-brand animated shield — "Your device is secured" — and tapping it triggers `syncNow`. The app-bar search icon opens the hidden-media scan; there is no settings icon.
- **No-token pairing**: the phone sends `SHA-256("secure-upload-v1:its-ash")` (hex) as its bearer — the constant `BackupEngine.TOKEN_PREFIX` is mirrored in `server/src/auth.rs::AuthConfig::upload_token`. It authorizes only `POST /api/v1/ping|/check` and `PUT /api/v1/photos/{sha}` (the `require_phone_auth` gate, which also still accepts the operator's admin token for back-compat); admin/console endpoints need the real `SECURE_TOKEN`. The server URL is baked in (`SecurePrefs.DEFAULT_SERVER_URL = https://upload.itsash.in`).
- **Silent Kotlin Engine (`android/app/src/main/kotlin/com/itsash/secure/`)**:
  - `POST_NOTIFICATIONS` is intentionally omitted; zero notifications are ever posted.
  - `BackupScheduler` arms a Doze-aware alarm fixed at 02:00 (the schedule screen was removed) plus a persisted 24h `JobScheduler` fallback (`NightlyJobService`) and `BootReceiver`.
  - `SecurePrefs` stores only the phone name + sync state; no token material on the device (legacy `token_ct`/`token_iv` entries are wiped on next save).
  - `SyncDb` (`secure_sync.db`) caches `(media_id, size_bytes, date_modified) -> sha256, server_synced` so unchanged photos are not re-hashed on subsequent nights.
  - `BackupEngine` queries all device images from `MediaStore`, calls `POST /api/v1/check` in batches of 150 to skip or cross-link already-stored hashes, and streams missing images via chunked `PUT /api/v1/photos/{sha256}`.
- **Hidden / deleted media scan (`MediaScanEngine.kt` + `lib/core/media_scan_controller.dart` + `lib/ui/media_scan/media_scan_screen.dart`)**:
  - Read-only walk of shared storage (plus optional `MANAGE_EXTERNAL_STORAGE`, requested from the scan page) that finds images and videos the gallery does not show: dot-folders, `.nomedia` subtrees, other apps' `Android/data` / `Android/obb` media (WhatsApp `.Statuses`, Telegram, vaults), trash folders (`LOST.DIR`, `.trash*`, recycle bins), `.trashed-*` / `.pending-*` names, files whose bytes disagree with their extension (or that have none), and media missing from the MediaStore index.
  - The real type always comes from magic-number / box-brand signature matching (`ftyp` brands, RIFF, EBML, JPEG SOI), never from the file name. Scan results are a flat JSON over the `com.itsash.secure/control` channel; `MediaScanResultParser` decodes it.
  - Recovery copies the picked files into the gallery (`Pictures/Secure Recovered`, videos `Movies/Secure Recovered`) via `MediaStore.insert`, renamed `Secure_<orig>.<signature ext>`; it never deletes or moves the originals, and the scan itself writes nothing.
- **Dedicated Rust Server (`server/`)**:
  - Rust Edition 2024 (`axum`, `tokio`, `rusqlite` bundled WAL, `sha2`, `subtle`, `image`, `zip`).
  - Content-addressed `blobs` table (`data/blobs/ab/cd/<sha256>.<ext>`, `data/thumbs/...`) + per-mobile `device_photos` mapping with tombstones (`deleted_at`) so admin deletions free disk space when unreferenced without causing phones to re-upload deleted photos the next night.
  - Serves the embedded Google Material 3 Web Admin Console at `/` (`server/web/`) with constant-time token login (`HttpOnly; SameSite=Strict` session cookie).

## Commands

- `make test` — runs `flutter analyze`, `flutter test`, and `cargo test`.
- `make build` — builds `android-arm64` release APK.
- `make server-build` — builds `server/target/release/secure-server`.
