#!/usr/bin/env sh
# Backend token validation checks (plan 4.2, FR-Z3/FR-Z4, T11).
# Fetches the logged-in user's access token from oauth2-proxy on the Docker network and
# calls the backend directly with valid, tampered and (optionally) expired tokens.
# The token is never printed.
#
# Needs Docker: run from Git Bash on Windows (WSL has no Docker socket).
# Usage: COOKIE_HEADER='_oauth2_proxy=<value>' EXPECT_ROLE=none|admin [WAIT_EXPIRY=1] ./tests/backend-token.sh
#   COOKIE_HEADER  the whole Cookie header value (include _oauth2_proxy_0=...; _oauth2_proxy_1=... if split)
#   EXPECT_ROLE    admin for alice, none for bob (default none)
#   WAIT_EXPIRY=1  also wait ~5 min for the token to expire and expect 401 (T11)
set -u
NET=nginx-auth0-gateway_default
: "${COOKIE_HEADER:?set COOKIE_HEADER}"
EXPECT_ROLE=${EXPECT_ROLE:-none}
fail=0
dcurl() { MSYS_NO_PATHCONV=1 docker run --rm --network "$NET" curlimages/curl "$@"; }
code()  { dcurl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $1" "http://backend:3000$2"; }
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (expected $2, got $3)"; fail=1; fi; }

TOKEN=$(dcurl -s -D - -o /dev/null -H "Cookie: $COOKIE_HEADER" http://oauth2-proxy:4180/oauth2/auth \
  | tr -d '\r' | sed -n 's/^[Xx]-[Aa]uth-[Rr]equest-[Aa]ccess-[Tt]oken: //p')
[ -n "$TOKEN" ] || { echo "FAIL could not get an access token (cookie expired or invalid?)"; exit 2; }
case "$TOKEN" in *.*.*) echo "got a JWT access token (${#TOKEN} chars)";; *) echo "FAIL token is not a JWT (opaque: check Default Audience)"; exit 2;; esac

check "valid token /app/"        200 "$(code "$TOKEN" /app/)"
check "valid token /api/"        200 "$(code "$TOKEN" /api/)"
if [ "$EXPECT_ROLE" = admin ]; then
  check "admin role /admin/"     200 "$(code "$TOKEN" /admin/)"
else
  check "no role /admin/ (backend enforces)" 403 "$(code "$TOKEN" /admin/)"
fi

# Tampered payload: change one character of the middle part
H=$(printf %s "$TOKEN" | cut -d. -f1); P=$(printf %s "$TOKEN" | cut -d. -f2); S=$(printf %s "$TOKEN" | cut -d. -f3)
c=$(printf %s "$P" | cut -c10); n=A; [ "$c" = A ] && n=B
P2="$(printf %s "$P" | cut -c1-9)$n$(printf %s "$P" | cut -c11-)"
check "tampered payload /app/"   401 "$(code "$H.$P2.$S" /app/)"
# Tampered signature
c=$(printf %s "$S" | cut -c5); n=A; [ "$c" = A ] && n=B
S2="$(printf %s "$S" | cut -c1-4)$n$(printf %s "$S" | cut -c6-)"
check "tampered signature /app/" 401 "$(code "$H.$P.$S2" /app/)"
check "unsigned (alg none) /app/" 401 "$(code "$(printf '{"alg":"none","typ":"JWT"}' | base64 | tr -d '=\n' | tr '+/' '-_').$P." /app/)"

if [ "${WAIT_EXPIRY:-0}" = 1 ]; then
  echo "waiting 310 s for the access token to expire..."; sleep 310
  check "T11 expired token /app/" 401 "$(code "$TOKEN" /app/)"
fi
exit $fail
