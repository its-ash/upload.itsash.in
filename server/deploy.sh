#!/usr/bin/env bash
# Pull the latest main and rebuild+restart the Secure server.
# Intended to be called by the GitHub webhook receiver (webhook-secure.sh)
# or by hand. Safe to run concurrently: a deploy lock skips extra runs,
# and the final pass always catches the newest commit.
set -u
cd /home/upload.itsash.in/server || exit 1

LOCK=/tmp/secure-deploy.lock
if ! mkdir "$LOCK" 2>/dev/null; then
    echo "$(date -Is) deploy already running; skipping" >&2
    exit 0
fi
trap 'rmdir "$LOCK"' EXIT

# Serialize with any already-running pull/build (e.g. GitHub Actions or pm2).
flock 9 || true
exec 9>/tmp/secure-deploy.lockfd

export PATH="$HOME/.cargo/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
. "$HOME/.cargo/env" 2>/dev/null || true

echo "$(date -Is) pulling…"
git fetch origin main --quiet
LOCAL=$(git rev-parse HEAD)
REMOTE=$(git rev-parse origin/main)
if [ "$LOCAL" = "$REMOTE" ]; then
    echo "$(date -Is) already at $LOCAL; nothing to do"
    exit 0
fi

echo "$(date -Is) resetting to $REMOTE"
git reset --hard origin/main --quiet || exit 1

echo "$(date -Is) building release…"
cargo build --release --quiet || {
    echo "$(date -Is) build FAILED; staying on previous binary" >&2
    exit 1
}

echo "$(date -Is) restarting pm2 process…"
pm2 restart secure-server --update-env --silent
pm2 save --silent

echo "$(date -Is) deploy of $REMOTE done"
