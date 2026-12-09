# Shared helpers for tests/smoke.sh and scripts/latency.sh (sourced, not executed).
# Provides: BASE, CA, gcurl (curl with the local CA), cookie_header.

BASE=${BASE:-https://localhost}

# Locate the mkcert root CA. mkcert is often missing from PATH on Windows (see findings appendix).
find_ca() {
  if [ -n "${CA:-}" ]; then printf %s "$CA"; return; fi
  mk=$(command -v mkcert 2>/dev/null || true)
  if [ -z "$mk" ] && [ -n "${LOCALAPPDATA:-}" ]; then
    mk=$(ls "$LOCALAPPDATA"/Microsoft/WinGet/Packages/FiloSottile.mkcert_*/mkcert.exe 2>/dev/null | head -n1)
  fi
  [ -n "$mk" ] && printf '%s/rootCA.pem' "$("$mk" -CAROOT | tr -d '\r')"
}
CA=$(find_ca)
if [ -z "$CA" ] || [ ! -f "$CA" ]; then
  echo "Cannot find the mkcert root CA. Set CA=/path/to/rootCA.pem" >&2; exit 2
fi

# --ssl-no-revoke: Windows schannel curl rejects mkcert certs (no revocation info). Harmless elsewhere.
gcurl() { curl -s --cacert "$CA" --ssl-no-revoke "$@"; }

# The Cookie header to send. COOKIE_HEADER is the whole header value, which copes with a split
# session cookie (_oauth2_proxy_0=...; _oauth2_proxy_1=...). COOKIE is the single-cookie shortcut.
cookie_header() {
  if [ -n "${COOKIE_HEADER:-}" ]; then printf %s "$COOKIE_HEADER"
  elif [ -n "${COOKIE:-}" ]; then printf '_oauth2_proxy=%s' "$COOKIE"; fi
}
