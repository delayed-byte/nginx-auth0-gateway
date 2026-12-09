# Findings: NGINX + Auth0 authentication gateway prototype

| | |
|---|---|
| **Date** | 2026-12-08 |
| **Stack** | NGINX 1.30 (open source) · oauth2-proxy v7.15.6 (upgraded from 1.28 / v7.9.0 after review, 3.13) · Auth0 free tenant · Node.js + Express backend · Docker Compose |
| **Requirements** | [PRD.md](PRD.md) (goals G1–G5, tests T1–T13) |
| **Recommendation** | **Adopt with changes** (section 6) |

## Summary

Open-source NGINX with oauth2-proxy works as a single authentication gateway in front of Auth0. Login at the
edge, identity forwarding, role gating and token refresh all work, and the backend carries no login code.
The auth check adds about **1.5 ms at p50** per request, and a token refresh adds one Auth0 round trip
(about 0.6 s) every `COOKIE_REFRESH`.

The pattern needs changes before production. The most important are a shared session store and a decision
on machine-to-machine traffic. The query strings lost on the login redirect are fixed (3.4). One test is still
open: the fresh-clone run (T13).

## 1. Result per goal (G1–G5)

| Goal | Result | Evidence |
|------|--------|----------|
| G1 Login at the edge | **Proven**, with one gap | T2 and T3 passed in the browser. `/app/` and `/admin/` redirect to `/oauth2/start`, which uses PKCE S256 (3.5). **Gap:** deep links with several query parameters lose all but the first (3.4). |
| G2 Identity forwarding | **Proven** | T3: the backend receives user, email, groups and a JWT access token (bob and alice, 2026-12-08). T10: spoofed `X-Auth-Request-*` headers never reach the backend on public or protected routes (smoke test). The backend never calls Auth0 for identity. |
| G3 Role-based access | **Proven** | T4: bob gets the 403 page on `/admin/`. T5: alice gets 200 with `roles: ["admin"]` and `groups: admin`. The backend enforces the role on its own too (3.6, 3.7). Roles change only at login or refresh (3.8). |
| G4 Session lifecycle | **Proven** | T6 logout ends both sessions (browser). T8 refresh works: `issuedAt` moved, a new cookie was issued, and the session stayed valid for 24 min of activity (3.9). Sessions have no absolute limit at the gateway (3.9). T9 tampered cookie is rejected. T11 expired token is rejected by the backend. T7: after 14.5 min idle the gateway rejected bob's cookie and sent the browser to login (browser, 2026-12-08). |
| G5 Reproducibility | **Partly proven** | The whole stack runs with one `docker compose up --build` after `.env` and certs (Phase 2). T12: only NGINX is exposed. **Not run:** T13 fresh clone within 30 min. |

Automated evidence: `./tests/smoke.sh` passed 18 of 18 checks as bob (`EXPECT_ROLE=none`) and as alice
(`EXPECT_ROLE=admin`) on 2026-12-08. After the review fixes (3.13), the extended script passed 21 of 21 as alice on
oauth2-proxy v7.15.6.

### Phase 2 stack checks (2026-12-08)

| Check | Result |
|---|---|
| `https://localhost/health` with the mkcert CA | 200 `{"status":"ok"}`, no browser certificate warning |
| `http://localhost/health` | 301 to `https://localhost/health` |
| T12: `http://localhost:3000/health` from the host | connection refused (exit 7) |
| oauth2-proxy `:4180` from the host | not reachable |
| `docker compose logs oauth2-proxy` | OIDC discovery completed |
| nginx access log | `gateway` format shows `user=`, `rt=` and `urt=` |

## 2. Latency

`scripts/latency.sh`, 2026-12-08 23:36 UTC, alice's session. Each run is 500 sequential requests per path
after 20 warm-up requests, over one keep-alive TLS connection from the Windows host to Docker Desktop.
`/public/` and `/app/` hit the same backend echo handler. The only difference is the `auth_request` call to
oauth2-proxy (and the backend's JWT check on `/app/`). There were no non-200 responses.

| Path | p50 (ms) | p95 (ms) | p99 (ms) | mean (ms) |
|------|---------:|---------:|---------:|----------:|
| `/public/` (run 1) | 1.58 | 2.37 | 2.76 | 1.72 |
| `/app/` (run 1) | 3.18 | 4.96 | 6.38 | 3.53 |
| `/public/` (run 2) | 1.57 | 2.60 | 3.73 | 1.79 |
| `/app/` (run 2) | 3.09 | 5.53 | 8.06 | 3.59 |
| **Auth overhead** | **≈ 1.5** | **≈ 2.5–3** | | **≈ 1.8** |

- The overhead covers the subrequest to oauth2-proxy (cookie decrypt and validate) and the backend's JWT
  validation against cached JWKS. Both are small next to real network and application time.
- **Refresh cost:** when the session is older than `COOKIE_REFRESH`, the request that triggers the refresh
  waits for Auth0's token endpoint. One sample took **626 ms** (oauth2-proxy log). With `COOKIE_REFRESH=2m`
  a user sees this about once every 2 minutes of activity.
- Limits: concurrency 1, on a single laptop. Load at concurrency and over a real network was not measured.

## 3. Gaps found

### 3.1 The nginx image's stock `default.conf` shadows the gateway config

`nginx:1.28-alpine` ships `/etc/nginx/conf.d/default.conf`, a server block that listens on port 80 for
`localhost` and serves `/usr/share/nginx/html`. The `envsubst` template step writes `gateway.conf` into the
same directory. Both files declare `listen 80; server_name localhost;`, and nginx loads `conf.d/*.conf` in
alphabetical order, so `default.conf` wins.

- **Symptom:** `http://localhost/` returned `403 Forbidden` ("directory index of /usr/share/nginx/html/ is
  forbidden") instead of the 301 redirect. HTTPS was unaffected because only `gateway.conf` listens on 443.
- **Why it is easy to miss:** the gateway config itself is correct and `nginx -t` passes. The only warning
  sign is the wrong response on port 80.
- **Fix:** `nginx/empty.conf` is mounted over `/etc/nginx/conf.d/default.conf` in `docker-compose.yml`.
  Renaming the template to `default.conf.template` would also work, but it hides the reason.
- **Production note:** never rely on the image's default server block. Either remove it in the image or
  mount over it.

### 3.2 oauth2-proxy exits if Auth0 is unreachable at start-up

On the first `docker compose up` after Docker Desktop had just started, oauth2-proxy logged
`TLS handshake timeout` while fetching `https://<tenant>/.well-known/openid-configuration` and exited. A
second start succeeded.

- oauth2-proxy performs OIDC discovery once at start-up and does not retry. If the container's outbound
  network is not ready, the container stops and nginx then fails every auth subrequest.
- The Compose file now sets `restart: on-failure` on oauth2-proxy, so it recovers; there is still no
  health check.
- **Production note:** add `restart: on-failure` (or an orchestrator equivalent) and a health check on
  `/ping`, and alert on oauth2-proxy restarts. This also means the gateway has a hard dependency on Auth0
  availability at *start-up*, not only at login.

### 3.3 Default Audience requires an explicit application grant

With **Per-app authorization** on the API, setting the tenant Default Audience is not enough: Auth0 rejects
the `/authorize` request for any application that has no user-access grant on the API
(`Client "<id>" is not authorized to access resource server "https://api.gateway.local"`). The error is
returned as a redirect to the callback URL, so in the gateway it would surface as an oauth2-proxy callback
error rather than an Auth0 page.

- **Found:** 2026-12-08, before Phase 3, with an unauthenticated `/authorize` probe. After the grant the probe redirects to `/u/login`.
- **Fix:** Gateway API → Application Access → authorize `nginx-gateway` for user access.
- **Production note:** because oauth2-proxy cannot send `audience`, the tenant default and the grant must
  be managed together. Add the probe to the setup checklist.

### 3.4 `rd=$request_uri` is not URL-encoded (fixed 2026-12-08)

`@login` returns `302 /oauth2/start?rd=$request_uri`. A protected URL with more than one query parameter
would lose everything after the first `&`. Open-source NGINX has no URL encoder (needs njs or Lua).
**Confirmed in the browser (user, 2026-12-08):** logged out, `/app/?a=1&b=2` returned to the app without `b=2`. Impact: deep links with several query parameters lose all but the first after login. Single-parameter links and plain paths are unaffected. Options: accept for the prototype, add njs/Lua to encode `$request_uri`, or (partial) a `map` that rewrites `&` to `%26` for a fixed number of parameters.

**Fix:** `@login` now proxies to oauth2-proxy's `/oauth2/start` with `X-Auth-Request-Redirect: $request_uri`
instead of redirecting with `rd=`, so oauth2-proxy does the encoding. Verified by curl: `/app/x?a=1&b=2`
yields an Auth0 `state` carrying the full `/app/x?a=1&b=2`. `tests/smoke.sh` now checks this. A full browser
round trip is still to be repeated.

### 3.5 Phase 3 evidence without a login (curl, 2026-12-08)

| Check | Result |
|---|---|
| T1 `/health` | 200 |
| `/app/`, `/admin/` without session | 302 to `/oauth2/start?rd=...`; `/oauth2/start` then redirects to the Auth0 `/authorize` with PKCE S256 and scopes `openid profile email offline_access` |
| `/api/` without session | 401 `{"error":"unauthorized"}`, no redirect (FR-G7) |
| `/oauth2/auth`, `/oauth2/auth_admin` from outside | 404 (internal) |
| T10 on `/public/` with spoofed `X-Auth-Request-User` and `Authorization` | backend sees `null` for every identity header |
| `/signed-out`, `/`, `/nope`, T12 `:3000` | 200, 302 to `/app/`, 404, connection refused |
| rendered `gateway.conf` | `${AUTH0_*}` fully substituted, `nginx -t` passes |

Browser results (user, 2026-12-08): T2, T3 and T6 passed. The access log shows `user=auth0|<id>` on protected routes (NFR-3); unauthenticated requests to protected routes log an empty `user=` (the 302 comes from the failed auth subrequest) while public routes log `-`.

oauth2-proxy adds `approval_prompt=force` to the authorize URL; Auth0 ignores it.

### 3.6 `claimIncludes` returns 401, not 403, for a missing role

`express-oauth2-jwt-bearer` 1.11.0 throws `InvalidTokenError` (HTTP 401) when `claimIncludes` fails, so a
valid token without the `admin` role was rejected as 401 (found 2026-12-08 with bob's real token on the
backend `/admin/`). A caller cannot tell "log in again" from "you lack the role". The plan's expectation of
403 was wrong for this library.

- **Fix:** `backend/src/server.js` uses a small `requireAdmin` middleware that returns 403
  `insufficient_role`. Missing-token 401s now carry `error: "unauthorized"` instead of `server_error`.
- **Gateway behaviour is unaffected:** oauth2-proxy `allowed_groups` already returns 403 at the edge (T4).
- **Production note:** do not rely on a library's claim helper for status codes; test the 401/403 split.

### 3.7 Backend token validation evidence (2026-12-08, bob's real session, calls direct to the backend)

| Check | Result |
|---|---|
| Access token is a JWT (not opaque), 850 chars | yes |
| Valid token on `/app/`, `/api/` | 200 |
| Tampered payload, tampered signature, `alg: none` | 401 each |
| T11 expired token (after 310 s) | 401 |
| No token, garbage token, malformed JWT | 401 |
| Valid token without role on `/admin/` | 401 before the 3.6 fix; **403 after** (bob, re-tested 2026-12-08) |
| T4: bob opens `/admin/` in the browser | 403 page (user-confirmed) |
| T5: alice opens `/admin/` in the browser | 200 (user-confirmed) |
| Alice's access token on the backend `/admin/` | 200; token carries the `admin` role |

`tests/backend-token.sh` needs Docker, so run it from Git Bash on Windows, not from WSL (no Docker socket).

### 3.8 Roles are read at login and refresh, not per request

The roles claim comes from the Action when the token is issued, so oauth2-proxy and the backend both see the
role as it was at login (or at the last refresh). Removing or granting a role in Auth0 takes effect only
after the user logs in again or, if the Action also runs on refresh-token exchange, at the next refresh
(every `COOKIE_REFRESH`, 2 min here, while the user is active). Because sessions slide (3.9), a removed role
can otherwise persist for as long as the user stays active. Not tested separately. Production: keep sessions and tokens short for sensitive roles, or add a revocation
check.

### 3.9 Token refresh works; `COOKIE_EXPIRE` is an idle limit, not an absolute one (T8)

Evidence (2026-12-08, alice's session, curl through the gateway):

- Alice logged in at about 23:32:53 (`issuedAt` of the first token). At 23:36:16 a request to `/app/` made
  oauth2-proxy log `Refreshing session ... SessionAge: 3m15s`. The response carried `token.issuedAt`
  **23:36:09** and a new `Set-Cookie: _oauth2_proxy=...; Max-Age=600; HttpOnly; Secure; SameSite=Lax`. NGINX's
  `auth_request_set` passthrough of `Set-Cookie` works.
- The following request with the refreshed cookie needed no refresh, and so carried no `Set-Cookie`.

**Idle or absolute?** A loop then reused the cookie jar every 150 s from 23:39 to 23:57 (8 requests):

| Request (UTC) | Status | `token.issuedAt` | `Set-Cookie` | oauth2-proxy `SessionAge` before refresh |
|---|---|---|---|---|
| 23:39:19 | 200 | 23:39:11 | yes | 3m01s |
| 23:41:50 – 23:54:26 (5 requests) | 200 each | refreshed each time | yes | about 2m30s each |
| 23:56:57 | 200 | 23:56:49 | yes | 2m30s |

- The session was still valid **24 minutes after login**, well past `COOKIE_EXPIRE=10m`. Each refresh
  re-issues the cookie with `Max-Age=600` and resets the session age. `COOKIE_EXPIRE` is therefore a
  **sliding (idle) limit**: a session expires only after 10 minutes without a request.
- **Consequence:** oauth2-proxy itself sets **no absolute session lifetime**. An active session lives as long
  as Auth0 keeps issuing tokens from the refresh token. The absolute cap must come from Auth0 (refresh-token
  absolute lifetime and rotation settings in the application) or from forcing re-login elsewhere.
- Refresh-token rotation is evidently off or tolerant: the browser still holds the original refresh token
  after this curl session refreshed eight times. With rotation on, one of the two copies would be revoked.
- **T7 confirms the idle side (browser, 2026-12-08):** bob logged in at 16:33:42 local and made no requests until
  16:48:14 (14.5 min). That request got `302` to `/oauth2/start` with an empty `user=` in the access log.
  Auth0 then showed a consent screen but no password prompt: the gateway session ended, the Auth0 session did
  not. To force a password after idle expiry, shorten Auth0's own session lifetime or send `prompt=login`.

### 3.10 `/m2m/` is not routed at the gateway (FR-Z5, P2, not built)

The `gateway-m2m` client exists in Auth0 and the backend has a `/m2m` route, but the NGINX location from
plan §4.3 was not added, so `https://localhost/m2m/` returns 404. Machine clients can only reach `/api/`,
which needs a browser session cookie, so **the gateway has no path for service-to-service calls today**.

- Plan §4.3's design would pass the bearer token through and let the backend validate it, so the gateway
  would enforce nothing on that route.
- The alternative is oauth2-proxy's `skip_jwt_bearer_tokens` with `extra_jwt_issuers`, which lets the gateway
  validate bearer tokens too. M2M tokens carry no email, so claim mapping is needed.
- **Decision needed before production:** which of the two models to adopt for API clients.

### 3.11 Session cookie size

The whole session (ID, access and refresh tokens) lives in an encrypted cookie. Measured on 2026-12-08:
alice's refreshed cookie is **2,604 characters**, bob's is similar, and both are single unsplit
`_oauth2_proxy` cookies. oauth2-proxy splits cookies at about 4 KB into `_oauth2_proxy_0`, `_1`, ....

- Every request to the domain carries this cookie, static assets included.
- More roles, larger custom claims or a longer ID token push it over the split point. Splitting was not
  exercised, and refresh with a split cookie is untested (plan §11).
- NGINX buffers were raised (`large_client_header_buffers 4 32k`, `proxy_buffer_size 32k`) as a precaution.
- NGINX copies only **one** `Set-Cookie` from the auth subrequest (`$upstream_http_set_cookie`), so a refresh
  of a split session would reach the browser incomplete. Unsplit sessions (the case measured) are fine.
- Logout clears the cookie and ends the Auth0 session, but a copy of the old cookie stays valid until it
  expires, and with sliding refresh (3.9) it can be kept alive. Nothing revokes the refresh token inside it.
- **Production fix:** the Redis session store, which keeps only a session ID in the cookie. It removes the
  split, and sign-out deletes the server-side session. Pair it with an absolute lifetime (3.9).

### 3.12 Default audience is tenant-wide

oauth2-proxy has no option to send `audience` to Auth0, so the prototype sets the tenant **Default Audience**
to `https://api.gateway.local` (and needs the grant in 3.3). Every application in the tenant that does not
ask for an audience now gets access tokens for this API. That is fine for a dedicated dev tenant. In a shared
production tenant it couples unrelated applications to the gateway's API. Options: a dedicated tenant (or
Auth0 custom domain per environment), or a gateway that can send `audience` (NGINX Plus, section 5, to be
verified).

### 3.13 Security review fixes (2026-12-08)

An external review of the repository and the running stack led to these changes. The unauthenticated
smoke tests (15 checks) pass after them.

| Issue | Change |
|---|---|
| NGINX 1.28.3 has HTTP/2 advisories; HTTP/2 is on | Image `nginx:1.30-alpine` (1.30.8 at the time). Pin the digest and scan it in CI for production. |
| oauth2-proxy v7.9.0 predates the fix for credentials in callback error logs (GHSA-hhqp-vx7f-5c6m) | Image `v7.15.6`. |
| Ports 80/443 bound to all interfaces | Bound to `127.0.0.1`; not reachable from the LAN address (checked). |
| HTTP redirect used the client's `Host` | Redirects to `https://localhost` always. |
| Access log recorded the OAuth `code` and `state` | NGINX logs no query strings at all (matching only the callback path would miss alternate spellings); oauth2-proxy excludes `/oauth2/callback` from its request log (logins still appear in its auth log). Checked with a fake callback: no value appears in either log. |
| NFR-3: auth subrequest status missing from the log | New `auth=` field. Browser tests showed `401` and `202`. The friendly 403 first logged `auth=-`: server-level `set` defaults re-ran after `error_page`'s internal redirect. Removed; a test NGINX container then logged `auth=403 user=bob` for the denial. |
| Recreated containers get new IPs; NGINX kept the old one | `upstream` blocks with `resolve` and Docker's DNS (`127.0.0.11`). |
| Backend's own 403 passed through as JSON on `/admin/` | `proxy_intercept_errors on` there, so both checks show the same page. |
| Deep links lost query parameters | See 3.4. The app's own query string is dropped from the `/oauth2/start` request, so an `rd=` in it cannot override the header. |
| Refreshed cookie dropped when the request ended in 4xx | `add_header Set-Cookie ... always`, also in `/errors/`, because `error_page` is an internal redirect that loses the location's headers (checked in a test NGINX container). The one-cookie limit remains (3.11). |
| Spoofing test passed on any non-empty body | Requires 200 and the backend echo, and also sends spoofed groups, token and `Authorization`. |
| Latency script reported invalid runs and used gawk-only `asort` | Exits 1 on any non-200 or missing sample; portable `sort`. |

Not changed: server-side sessions and logout revocation (3.11, section 4). oauth2-proxy v7.15 now warns
that `reverse_proxy` trusts `X-Forwarded-*` from any address; only NGINX can reach port 4180 here, but
production should set `trusted_proxy_ips`. v7.15 also refreshes groups from the refreshed token, which affects 3.8.

On 2026-12-08, the [browser acceptance run](../tests/manual-checklist.md#t3--t4--t5-login-and-roles) on
v7.15.6 passed T3, T4, and T6–T8 for Bob. Login returned to the full deep link, the friendly 403 preserved a
refreshed session, the gateway rejected the idle session after 11 min 23 s, and logout required a fresh
Auth0 sign-in. T5 and T9 were outside that browser run.

Also on v7.15.6, `EXPECT_ROLE=admin WAIT_EXPIRY=1 ./tests/backend-token.sh` with Alice's session passed all
7 checks (2026-12-08): oauth2-proxy handed out a JWT access token (859 chars); the backend accepted it on
`/app/`, `/api/` and `/admin/` (admin role present); it rejected a tampered payload, a tampered signature and
`alg: none`; and T11, the expired token after 310 s, got 401. The same script with Bob's session
(`EXPECT_ROLE=none`, 850-char token) also passed all 7, with the backend refusing his token on `/admin/`.
These calls go straight to the backend, so they do not cover T5 at the gateway. T5 then passed in the browser: Alice got 200 on `/admin/` with `groups: admin` and `roles: ["admin"]`, and
NGINX logged `auth=202`. Finally, `EXPECT_ROLE=admin ./tests/smoke.sh` with Alice's session passed all 21
checks, including T9 (tampered cookie rejected on `/app/` and `/api/`) and T10 on a protected route with
spoofed identity, groups, token and `Authorization` headers. **All T1–T12 now pass on v7.15.6**; only T13
(fresh clone) remains open.

## 4. Production needs

| Need | Why (evidence) | Suggested approach |
|------|----------------|--------------------|
| **High availability** for NGINX and oauth2-proxy | Every protected request depends on both. oauth2-proxy also exits if Auth0 is unreachable at start-up (3.2). | At least two replicas of each behind a load balancer. Restart policy plus a health check on oauth2-proxy `/ping` (the image has no shell, so check from the orchestrator). |
| **Shared session store (Redis)** | Cookie sessions are 2.6 KB and grow with claims (3.11). They cannot be revoked server-side: a stolen or pre-logout cookie works until expiry, and refresh of a split cookie is unreliable (3.11). | `session_store_type = redis`, with Redis HA (Sentinel or a managed service). Cookies then hold only a ticket. |
| **Secrets management and rotation** | The client secret and the cookie secret sit in `.env`. Rotating the cookie secret logs everyone out. | A secret manager (Vault, AWS or Azure equivalents) injected at start-up. Plan cookie-secret rotation for a quiet window. Consider `private_key_jwt` client authentication instead of a shared client secret. |
| **Rate limiting** | `/oauth2/start` and `/oauth2/callback` each trigger work with Auth0, and the login flow can be scripted. | `limit_req` on `/oauth2/` and on protected routes. Auth0 attack protection (brute force, bot detection) on the tenant. |
| **Real certificates** | mkcert is for local use only. | ACME (Let's Encrypt) or the corporate CA, with automated renewal and expiry alerts. HSTS once stable. |
| **Monitoring of auth failures** | The access log already records `user=`, status and timings (NFR-3). | Ship NGINX and oauth2-proxy logs. Alert on bursts of 401/403, callback errors, refresh failures, oauth2-proxy restarts and Auth0 latency. |
| **Return URL encoding** | Deep links lost query parameters after login (3.4). | Done: `X-Auth-Request-Redirect` instead of `rd=`. |
| **API client model** | No gateway path for M2M tokens (3.10). | Choose bearer passthrough or `skip_jwt_bearer_tokens`. |
| **Audience handling** | Tenant-wide default audience (3.12). | Dedicated tenant per environment, or a gateway that sends `audience`. |
| **Session timeouts** | Demo values (`10m`, `2m`) are too short for real use and refresh costs about 0.6 s (section 2). | For example 8 h idle expiry and 5–15 min refresh. Set the **absolute** limit with Auth0's refresh-token absolute lifetime, because `COOKIE_EXPIRE` slides (3.9). Turn on refresh-token rotation. Align with the role-change delay (3.8). |
| **No reliance on image defaults** | The stock `default.conf` shadowed the gateway on port 80 (3.1). | Build an image that removes it, or keep the mount-over. |

## 5. NGINX Plus comparison

NGINX Plus has a native OIDC module (first shipped in R34; R35 added RP-initiated logout and UserInfo
support; R36 added front-channel logout). With it, NGINX itself acts as the OIDC relying party.

| Area | This prototype (open source + oauth2-proxy) | NGINX Plus native OIDC |
|------|---------------------------------------------|------------------------|
| Components | NGINX plus an oauth2-proxy container | NGINX only; the **oauth2-proxy container goes away** |
| Per-request auth | `auth_request` subrequest over HTTP (≈ 1.5 ms p50) | In-process check, no extra hop |
| Logout | Hand-built, double-encoded `/logout` redirect chain (architecture §4) | Built-in RP-initiated logout (R35+) and front-channel logout (R36+) |
| Role gating | oauth2-proxy `allowed_groups` | `map` on claim variables in NGINX config |
| Session store | Cookie (Redis for production) | Handled by NGINX Plus (check how it is shared across replicas) |
| Cost | Free; oauth2-proxy is a CNCF-hosted open-source project | Per-instance subscription |

To verify before deciding (not tested here): refresh-token handling, sending an `audience` parameter (which
would remove 3.12), session sharing across replicas, and the URL-encoding of the return target (3.4).

**Is it worth the licence?** Not for this use case on its own. The open-source stack proved every goal it
was tested on, the overhead is small, and the main gaps (session store, M2M) need work on either path. Plus
becomes worth it if the organization already licenses NGINX Plus, runs many gateways (fewer moving parts per
gateway), or wants vendor support for the auth path. Revisit if logout across several applications becomes a
requirement, since front-channel logout is built in.

## 6. Recommendation

**Adopt with changes.** Centralizing authentication at NGINX with oauth2-proxy and Auth0 works, keeps login
code out of backends, and costs little latency. Before production:

1. Finish the open test: T13 (fresh clone).
2. Move sessions to Redis and run NGINX and oauth2-proxy with HA, health checks and restart policies.
3. Decide the API-client model (3.10) and the audience approach (3.12).
4. Fix or accept the return-URL query loss (3.4).
5. Add secrets management, rate limiting, real certificates and auth-failure monitoring (section 4).
6. Keep backend token validation (defense in depth). It caught the 401/403 library issue (3.6) and protects
   backends if the gateway is misconfigured.

Re-evaluate NGINX Plus native OIDC if the organization already has Plus licences or needs multi-app logout.

## Appendix: local environment notes (Windows)

These cost time during Phase 2 and belong in the README troubleshooting section.

- **mkcert not on PATH:** a WinGet install does not always update PATH for already-open terminals or IDE
  sessions. Start a new terminal, or call the binary from
  `%LOCALAPPDATA%\Microsoft\WinGet\Packages\FiloSottile.mkcert_Microsoft.Winget.Source_8wekyb3d8bbwe`.
- **`mkcert -install` shows a Windows dialog** asking to trust the new root CA. It blocks until someone
  clicks **Yes**. Restart the browser afterwards so it picks up the CA.
- **curl on Windows fails with `schannel: the revocation status is unknown`** for mkcert certificates,
  which carry no revocation information. Pass `--ssl-no-revoke` (together with `--cacert`). `tests/smoke.sh`
  needs the flag when run from Git Bash on Windows.
- **Git Bash rewrites paths** such as `/etc/nginx/...` in `docker compose exec` arguments. Set
  `MSYS_NO_PATHCONV=1` for those commands.
