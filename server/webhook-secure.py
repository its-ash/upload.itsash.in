#!/usr/bin/env python3
"""GitHub webhook receiver for the Secure server.

Listens on 127.0.0.1:9681; nginx proxies https://upload.itsash.in/webhook to
it. Validates the GitHub HMAC-SHA256 signature, then runs deploy.sh in the
background. Managed by systemd (secure-webhook.service).

The shared secret lives in /etc/secure-webhook/secret (root-only, one line).
"""

import hashlib
import hmac
import http.server
import os
import subprocess
import threading

SECRET_FILE = "/etc/secure-webhook/secret"
DEPLOY = "/home/upload.itsash.in/server/deploy.sh"
LOG = "/var/log/secure-webhook-deploy.log"
PORT = int(os.environ.get("WEBHOOK_PORT", "9681"))

with open(SECRET_FILE, "rb") as f:
    SECRET = f.read().strip()


def log(msg: str) -> None:
    print(f"{__import__('datetime').datetime.now().isoformat(timespec='seconds')} {msg}", flush=True)


def signature_ok(body: bytes, header: str) -> bool:
    if not header.startswith("sha256="):
        return False
    want = hmac.new(SECRET, body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(header[7:].lower(), want)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self) -> None:  # noqa: N802 (stdlib naming)
        if self.path in ("/health", "/health/"):
            self._reply(200, "ok")
        else:
            self._reply(404, "not found")

    def do_POST(self) -> None:  # noqa: N802 (stdlib naming)
        length = int(self.headers.get("Content-Length", "0") or 0)
        body = self.rfile.read(length) if length else b""
        sig = self.headers.get("X-Hub-Signature-256", "")
        event = self.headers.get("X-GitHub-Event", "push")

        if not signature_ok(body, sig):
            log(f"403 bad signature ({self.path}, {event}, {len(body)} bytes)")
            self._reply(403, "bad signature")
            return

        if self.path.split("?")[0].rstrip("/") != "/webhook":
            self._reply(404, "not found")
            return

        if event != "push" or b'"refs/heads/main"' not in body:
            log(f"200 ignored: event={event} not a push to main")
            self._reply(200, "ignored")
            return

        log("202 push to main accepted; launching deploy")
        threading.Thread(target=self._deploy, daemon=True).start()
        self._reply(202, "deploying")

    @staticmethod
    def _deploy() -> None:
        env = dict(os.environ)
        env["HOME"] = env.get("HOME", "/root")
        env["PATH"] = f"{env['HOME']}/.cargo/bin:" + env.get("PATH", "/usr/local/bin:/usr/bin:/bin")
        with open(LOG, "ab") as out:
            subprocess.run([DEPLOY], stdout=out, stderr=subprocess.STDOUT, env=env)

    def _reply(self, code: int, text: str) -> None:
        payload = text.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, fmt: str, *args: object) -> None:
        return  # we do our own concise logging


if __name__ == "__main__":
    log(f"webhook receiver listening on 127.0.0.1:{PORT}")
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
