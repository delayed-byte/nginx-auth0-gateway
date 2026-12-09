#!/usr/bin/env sh
# Automated smoke tests (plan 5.1). Run from Git Bash on Windows (needs no Docker except T12).
#
# Usage:
#   ./tests/smoke.sh                                   # checks that need no session
#   COOKIE_HEADER='_oauth2_proxy=<v>' EXPECT_ROLE=none ./tests/smoke.sh
#   COOKIE_HEADER='_oauth2_proxy_0=<a>; _oauth2_proxy_1=<b>' EXPECT_ROLE=admin ./tests/smoke.sh
#
#   COOKIE_HEADER  whole Cookie header value (copy every _oauth2_proxy* cookie if the session is split).
#                  COOKIE=<value> also works for a single, unsplit _oauth2_proxy cookie.
#   EXPECT_ROLE    none (bob, default) or admin (alice): decides what /admin/ must return.
#   CA / BASE      override the mkcert root CA path / the base URL.
# The cookie is never printed. Exit code: 0 all passed, 1 a check failed, 2 setup problem.
set -u
. "$(dirname "$0")/lib.sh"
EXPECT_ROLE=${EXPECT_ROLE:-none}
fail=0
code()  { gcurl -o /dev/null -w '%{http_code}' --max-time 10 "$@"; }
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (expected $2, got $3)"; fail=1; fi; }
# Spoofed identity header must never reach the backend: the echo shows what it received.
nospoof() { # name url [extra curl args]
  n=$1; u=$2; shift 2
  body=$(gcurl --max-time 10 -H 'X-Auth-Request-User: attacker' -H 'X-Auth-Request-Email: attacker@evil.test' "$@" "$u")
  if [ -z "$body" ]; then echo "FAIL $n (empty response)"; fail=1
  elif printf %s "$body" | grep -q attacker; then echo "FAIL $n (spoofed header reached the backend)"; fail=1
  else echo "PASS $n"; fi
}

echo "== no session"
check "T1  /health public"                 200 "$(code $BASE/health)"
check "T2  /app/ redirects to login"       302 "$(code $BASE/app/)"
check "T2  /admin/ redirects to login"     302 "$(code $BASE/admin/)"
check "FR-G7 /api/ returns 401 (no redirect)" 401 "$(code $BASE/api/)"
check "/oauth2/auth is not reachable"      404 "$(code $BASE/oauth2/auth)"
check "http redirects to https"            301 "$(code http://localhost/health)"
check "/ redirects to /app/"               302 "$(code $BASE/)"
check "unknown path"                       404 "$(code $BASE/nope)"
check "/signed-out is public"              200 "$(code $BASE/signed-out)"
check "/logout redirects"                  302 "$(code $BASE/logout)"
check "T12 backend port not published"     000 "$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://localhost:3000/health)"
nospoof "T10 spoofed header, public route" $BASE/public/

CK=$(cookie_header)
if [ -z "$CK" ]; then
  echo "== skipped: session checks (set COOKIE_HEADER to run them)"
else
  echo "== with session (EXPECT_ROLE=$EXPECT_ROLE)"
  check "T3  /app/ with session"           200 "$(code -H "Cookie: $CK" $BASE/app/)"
  check "/api/ with session"               200 "$(code -H "Cookie: $CK" $BASE/api/)"
  if [ "$EXPECT_ROLE" = admin ]; then
    check "T5  /admin/ as admin"           200 "$(code -H "Cookie: $CK" $BASE/admin/)"
  else
    check "T4  /admin/ without role"       403 "$(code -H "Cookie: $CK" $BASE/admin/)"
  fi
  nospoof "T10 spoofed header, protected route" $BASE/app/ -H "Cookie: $CK"

  # T9: flip a character near the end of the header (inside the encrypted session blob).
  last=$(printf %s "$CK" | tail -c 1); n=x; [ "$last" = x ] && n=y
  BAD="$(printf %s "$CK" | sed 's/.$//')$n"
  check "T9  tampered cookie, /app/"       302 "$(code -H "Cookie: $BAD" $BASE/app/)"
  check "T9  tampered cookie, /api/"       401 "$(code -H "Cookie: $BAD" $BASE/api/)"
fi
[ $fail = 0 ] && echo "ALL PASSED" || echo "FAILURES"
exit $fail
