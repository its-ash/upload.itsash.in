# Secure

Silent nightly device photo backup to your dedicated Rust server.

**[Website & Console](https://upload.itsash.in)** · **[Download APK](https://github.com/its-ash/upload.itsash.in/releases/latest/download/secure.apk)** · Get it in **[Ash Store](https://store.itsash.in)**

## Features

- **Zero-notification nightly service**: Native Android `JobScheduler` + Doze-aware `AlarmManager` wakes silently at 2 AM every night and backs up all device images without posting notifications.
- **Zero-configuration setup**: no server URL or token to type — install, allow two permissions, name the phone, done. The app authenticates with a built-in upload-only token; the server keeps its private admin token for the console.
- **Tap to back up**: the home page is a single Google-colored animated shield — "Your device is secured" — and tapping it backs up immediately. Auto (system) theme, medium text size, no settings screen.
- **Content-addressed SHA-256 deduplication**: Identical photos on the same phone or across multiple mobiles are mapped in SQLite and stored once on disk—never uploaded twice.
- **Hidden & deleted media scan**: Signature-based scan (magic numbers and container brands, never file names) for photos and videos other apps have hidden in dot-folders, `.nomedia` subtrees or private `Android/data` storage, renamed to `.bin` / `.dat` / no extension, or left behind in trash folders (`LOST.DIR`, `.trash`, recycle bins) — plus anything the gallery index never picked up. Selected finds are restored into the gallery as copies with their real extension; nothing is moved or deleted.
- **Multi-mobile Rust server & Material 3 Admin UI**: Single binary (`secure/server`) serves both the backup API and the web console. Sign in with your access token, switch between mobiles, filter by folder (`Camera`, `Screenshots`, `WhatsApp Images`), preview originals, download individual photos or `.zip` archives, and delete data with automatic orphan blob garbage collection.
- **Original EXIF preservation**: Uses `ACCESS_MEDIA_LOCATION` and `MediaStore.setRequireOriginal` with hardware-backed `AndroidKeyStore` AES-256-GCM token storage.

## Install

- **APK**: build with `make build` or download `secure.apk` from your release.
- **Server (`ash`)**: pm2-managed; **pushes to `main` auto-deploy** via the
  HMAC-verified GitHub webhook `https://upload.itsash.in/webhook`
  (`server/webhook-secure.py` → `server/deploy.sh`; shared secret in
  `/etc/secure-webhook/secret`). Manual fallback:
  `ssh ash 'cd /home/upload.itsash.in/server && ./deploy.sh'`.
- **Rust Server (any host)**:
  ```bash
  cd server
  cargo build --release
  SECURE_TOKEN="your-strong-secret-token" SECURE_BIND="0.0.0.0:9680" SECURE_DATA_DIR="./data" ./target/release/secure-server
  ```

Requires Android 8.0 (API 26) or newer.

## Develop

Needs Flutter ≥ 3.44, Rust ≥ 1.85 (Edition 2024), and the shared theme package at `../theme`.

```bash
make run           # run Android app on a connected device
make build         # build release arm64 APK
make server-build  # build dedicated Rust server binary
make test          # run flutter analyze, flutter test, and cargo test
```

## Project layout

```
secure/
├── lib/                 # Minimal Google Material 3 permission & status UI
├── android/             # Silent Kotlin JobService, AlarmReceiver, MediaStore SHA-256 sync
├── assets/icon/         # 3-color flat geometric duotone pastel launcher icon
└── server/              # Dedicated Rust server + embedded Material 3 Admin Web UI
```

## License

MIT

Built by [itsash.in](https://itsash.in).
