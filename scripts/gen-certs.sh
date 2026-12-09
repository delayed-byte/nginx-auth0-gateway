#!/usr/bin/env sh
set -eu
# mkcert is often missing from PATH in Git Bash after a winget install: fall back to the winget location.
MKCERT=$(command -v mkcert 2>/dev/null || true)
if [ -z "$MKCERT" ] && [ -n "${LOCALAPPDATA:-}" ]; then
  MKCERT=$(ls "$LOCALAPPDATA"/Microsoft/WinGet/Packages/FiloSottile.mkcert_*/mkcert.exe 2>/dev/null | head -n1 || true)
fi
[ -n "$MKCERT" ] || { echo "mkcert not found. Install it (see README prerequisites) or add it to PATH." >&2; exit 2; }
mkdir -p certs
"$MKCERT" -install
"$MKCERT" -cert-file certs/localhost.pem -key-file certs/localhost-key.pem localhost 127.0.0.1 ::1
echo "CA root for curl --cacert: $("$MKCERT" -CAROOT | tr -d '\r')/rootCA.pem"
