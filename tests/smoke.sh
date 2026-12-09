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
# Spoofed identity and token headers must never reach the backend: the echo shows what it received.
# Requires a 200 echo response, so an error page cannot pass by not containing the sentinel.
nospoof() { # name url [extra curl args]
  n=$1; u=$2; shift 2
  out=$(gcurl --max-time 10 -w '\n%{http_code}' \
    -H 'X-Auth-Request-User: attacker' -H 'X-Auth-Request-Email: attacker@evil.test' \
    -H 'X-Auth-Request-Groups: admin,attacker' -H 'X-Auth-Request-Access-Token: attacker' \
    -H 'Authorization: Bearer attacker' "$@" "$u")
  st=$(printf %s "$out" | tail -n 1); body=$(printf %s "$out" | sed '$d')
  if [ "$st" != 200 ]; then echo "FAIL $n (expected 200, got $st)"; fail=1
  elif ! printf %s "$body" | grep -q '"headers":{"user":'; then echo "FAIL $n (not the backend echo)"; fail=1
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
# Deep link with several query parameters must survive login (findings 3.4): oauth2-proxy puts the
# return URL in the OAuth state as "<nonce>:<url>", so the encoded URL must keep "&b=2".
# v7.15 encodes the URL inside state twice; accept single encoding too.
loc=$(gcurl -o /dev/null -w '%{redirect_url}' --max-time 10 "$BASE/app/x?a=1&b=2")
case "$loc" in
  *state=*%3A%252Fapp%252Fx%253Fa%253D1%2526b%253D2*|*state=*%3A%2Fapp%2Fx%3Fa%3D1%26b%3D2*) r=kept ;;
  *) r="lost" ;;
esac
check "deep link keeps all query params"   kept "$r"
loc=$(gcurl -o /dev/null -w '%{redirect_url}' --max-time 10 "$BASE/app/?rd=https://evil.test/")
case "$loc" in *evil.test*) r=overridden ;; *) r=ignored ;; esac
check "app rd= cannot override the return URL" ignored "$r"
check "http redirect ignores Host header"  "https://localhost/health" \
  "$(curl -s -o /dev/null -w '%{redirect_url}' --max-time 10 -H 'Host: evil.test' http://localhost/health)"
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
