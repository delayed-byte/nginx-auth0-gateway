#!/usr/bin/env sh
# End-to-end authentication overhead (plan 5.3, NFR-2): times /public/ against /app/ with the same
# backend echo handler. The difference covers the auth_request subrequest to oauth2-proxy AND the
# backend's JWT validation on /app/; it is not the subrequest alone.
# `hey` is not needed: one curl process fetches N URLs over a single keep-alive connection, so the TLS
# handshake is excluded from the timings.
#
# Usage: COOKIE_HEADER='_oauth2_proxy=<v>' [N=500] [WARMUP=20] ./scripts/latency.sh
#   (COOKIE=<v> works for an unsplit cookie; see tests/smoke.sh.) Needs a live session cookie.
# Requests are sequential (concurrency 1). The cookie is sent on both paths so request size matches.
# Output is milliseconds: p50, p95, p99, mean, plus a non-200 count.
# Exit code: 0 valid run, 1 invalid run (any non-200 or a missing sample), 2 setup problem.
set -u
. "$(dirname "$0")/../tests/lib.sh"
N=${N:-500}; WARMUP=${WARMUP:-20}
CK=$(cookie_header)
[ -n "$CK" ] || { echo "set COOKIE_HEADER (a logged-in session is needed for /app/)" >&2; exit 2; }

measure() { # path -> prints "p50 p95 p99 mean non200 samples"
  urls=""; i=0
  while [ $i -lt $((N + WARMUP)) ]; do urls="$urls -o /dev/null $BASE$1"; i=$((i + 1)); done  # -o applies per URL
  # shellcheck disable=SC2086  (word splitting of $urls is intended)
  curl -s --cacert "$CA" --ssl-no-revoke -H "Cookie: $CK" \
       -w '%{http_code} %{time_total}\n' $urls \
    | tail -n "$N" \
    | awk '{ print $1, $2 * 1000 }' \
    | sort -k2,2n \
    | awk '{ if ($1 != 200) bad++; t[NR] = $2; s += $2 }
           END { n = NR; if (n == 0) { print "- - - - 0 0"; exit }
                 printf "%.2f %.2f %.2f %.2f %d %d\n", t[int(n*0.50+0.5)], t[int(n*0.95+0.5)], t[int(n*0.99+0.5)], s/n, bad, n }'
}

echo "N=$N requests per path after $WARMUP warm-up, sequential, keep-alive"
printf '%-10s %8s %8s %8s %8s %6s %7s\n' path p50_ms p95_ms p99_ms mean_ms non200 samples
invalid=0
for p in /public/ /app/ /public/ /app/; do   # twice, to show run-to-run noise
  # shellcheck disable=SC2046
  set -- $(measure "$p")
  printf '%-10s %8s %8s %8s %8s %6s %7s\n' "$p" "$1" "$2" "$3" "$4" "$5" "$6"
  [ "$5" = 0 ] && [ "$6" = "$N" ] || invalid=1
done
if [ $invalid = 1 ]; then
  echo "INVALID RUN: non-200 responses or missing samples (expired session cookie?)" >&2; exit 1
fi
