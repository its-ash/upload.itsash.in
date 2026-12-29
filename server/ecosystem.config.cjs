module.exports = {
  apps: [
    {
      name: "secure-server",
      script: "./target/release/secure-server",
      interpreter: "none",
      cwd: __dirname,
      instances: 1,
      exec_mode: "fork",
      autorestart: true,
      watch: false,
      max_memory_restart: "512M",
      env: {
        RUST_LOG: "secure_server=info",
        SECURE_BIND: process.env.SECURE_BIND || "127.0.0.1:9680",
        SECURE_DATA_DIR: process.env.SECURE_DATA_DIR || "./data",
        SECURE_TOKEN: process.env.SECURE_TOKEN || "",
        SECURE_APK_URL:
          process.env.SECURE_APK_URL ||
          "https://github.com/its-ash/upload.itsash.in/releases/latest/download/secure.apk",
      },
      env_production: {
        NODE_ENV: "production",
        PORT: 9680,
        RUST_LOG: "secure_server=info",
        SECURE_BIND: process.env.SECURE_BIND || "127.0.0.1:9680",
        SECURE_DATA_DIR: process.env.SECURE_DATA_DIR || "./data",
        SECURE_TOKEN: process.env.SECURE_TOKEN || "",
        SECURE_APK_URL:
          process.env.SECURE_APK_URL ||
          "https://github.com/its-ash/upload.itsash.in/releases/latest/download/secure.apk",
      },
    },
  ],
};
