# Architecture

Refines PRD §6.2 with the real ports, paths and flows. Requirement IDs refer to [PRD.md](PRD.md).

## 1. Components and ports

```
                           ┌────────────────────────────┐
                           │           Auth0            │
                           │  OIDC provider, users,     │
                           │  `admin` role, Action that │
                           │  adds the roles claim      │
                           └─────────────▲──────────────┘
                                         │ HTTPS: /authorize, /oauth/token,
                                         │ JWKS, /v2/logout
 Browser                                 │
   │ :80  → 301 to HTTPS                 │
   │ :443 HTTPS (mkcert)                 │
   ▼                                     │
┌───────────────────────────────┐  auth_request   ┌──────────────────────────┐
│ NGINX  (only published ports) │ ──────────────► │ oauth2-proxy  :4180      │
│  TLS, routing, auth gating    │  /oauth2/auth   │  session cookie, token   │
│  /app/ /admin/ /api/          │  /oauth2/       │  refresh, OIDC login     │
│  /public/ /health /logout     │    auth_admin   │  (internal network only) │
│                               │ ◄────────────── └──────────────────────────┘
│                               │  202 / 401 / 403
│                               │  + X-Auth-Request-* response headers
└──────────────┬────────────────┘
               │ proxy_pass http://backend:3000
               │ + X-Auth-Request-User / -Email / -Groups
               │ + Authorization: Bearer <access token>
               ▼
┌───────────────────────────────┐
│ Sample backend  :3000         │  validates the JWT (signature, issuer,
│ Node.js + Express             │  audience, expiry) against Auth0's JWKS;
│ (internal network only)       │  /admin also checks the `admin` role
└───────────────────────────────┘
```

| Component | Image / source | Reachable from |
|-----------|----------------|----------------|
| NGINX | `nginx:1.28-alpine` | Host ports 80, 443 |
| oauth2-proxy | `quay.io/oauth2-proxy/oauth2-proxy` v7 | Compose network only (`expose: 4180`) |
| Backend | `./backend` (Node.js) | Compose network only (`expose: 3000`) |

Services talk to each other by service name over plain HTTP on the Compose network. Only the browser uses `https://localhost`.

### Route handling in NGINX

| Location | Auth subrequest | On 401 | On 403 | Identity headers |
|----------|-----------------|--------|--------|------------------|
| `/app/` | `/oauth2/auth` | 302 to `/oauth2/start?rd=<uri>` | n/a | set from auth response |
| `/admin/` | `/oauth2/auth_admin` (`allowed_groups=admin`) | 302 to login | `/errors/403.html` | set from auth response |
| `/api/` | `/oauth2/auth` | `401` JSON, no redirect | n/a | set from auth response |
| `/public/`, `/health` | none | n/a | n/a | stripped |
| `/oauth2/` | proxied to oauth2-proxy | | | |
| `/oauth2/auth`, `/oauth2/auth_admin` | `internal;` → 404 from outside | | | |

## 2. Login sequence (first visit to `/app/`)

```
Browser          NGINX            oauth2-proxy        Auth0            Backend
   │ GET /app/     │                    │                │                │
   │──────────────►│ auth_request       │                │                │
   │               │ /oauth2/auth ─────►│ no cookie      │                │
   │               │◄──────── 401 ──────│                │                │
   │◄─ 302 /oauth2/start?rd=/app/        │                │                │
   │ GET /oauth2/start?rd=/app/          │                │                │
   │────────────────────────────────────►│ state + PKCE   │                │
   │◄─ 302 Auth0 /authorize ─────────────│                │                │
   │ log in (username + password)        │                │                │
   │─────────────────────────────────────────────────────►│                │
   │◄─ 302 /oauth2/callback?code=… ──────────────────────│                │
   │────────────────────────────────────►│ POST /oauth/token (code+secret)  │
   │                                     │◄─ ID, access, refresh tokens ────│
   │◄─ 302 /app/ + Set-Cookie _oauth2_proxy (encrypted)    │                │
   │ GET /app/ (cookie)                  │                │                │
   │──────────────►│ /oauth2/auth ──────►│ cookie valid   │                │
   │               │◄─ 202 + X-Auth-Request-* ─│          │                │
   │               │ proxy_pass + identity headers + Bearer token ─────────►│
   │               │                                      │   validate JWT │
   │◄──────────────│◄──────────────────────── 200 JSON echo ───────────────│
```

Key points:

- The session (ID, access and refresh tokens) lives in an encrypted cookie. Large sessions are split into `_oauth2_proxy_0`, `_oauth2_proxy_1`.
- The browser never sees a token. NGINX adds `Authorization: Bearer …` only on the hop to the backend.
- On each `/oauth2/auth` call, oauth2-proxy refreshes the tokens when `COOKIE_REFRESH` has elapsed. NGINX copies the new `Set-Cookie` back to the browser (`identity-headers.conf`).
- When oauth2-proxy returns `202`, NGINX overwrites any client-supplied `X-Auth-Request-*` headers (FR-G6).

## 3. Role check (`/admin/`)

Same flow, but the subrequest is `/oauth2/auth_admin`, which calls oauth2-proxy's `/oauth2/auth?allowed_groups=admin`. The groups come from the roles claim (`https://gateway.example/roles`) that the Auth0 Action writes into the ID token.

| Caller | oauth2-proxy answers | NGINX does |
|--------|----------------------|------------|
| No session | 401 | Redirect to login |
| bob (session, no role) | 403 | Serve `/errors/403.html` |
| alice (`admin`) | 202 | Proxy to backend |

The backend repeats the check against the access token's roles claim, so a misconfigured gateway does not open `/admin/`.

## 4. Logout sequence (`/logout`)

```
Browser          NGINX            oauth2-proxy        Auth0
   │ GET /logout   │                    │                │
   │──────────────►│                    │                │
   │◄─ 302 /oauth2/sign_out?rd=<Auth0 /v2/logout?client_id=…&returnTo=…/signed-out>
   │ GET /oauth2/sign_out                │                │
   │────────────────────────────────────►│ clear cookie   │
   │◄─ 302 Auth0 /v2/logout ─────────────│                │
   │ GET /v2/logout?client_id=…&returnTo=https://localhost/signed-out
   │─────────────────────────────────────────────────────►│ end Auth0 session
   │◄─ 302 https://localhost/signed-out ─────────────────│
   │ GET /signed-out (static page)       │                │
```

Both sessions end: the gateway cookie (oauth2-proxy) and the Auth0 session. The next visit to `/app/` asks for the password again instead of logging in silently. `returnTo` must match an Allowed Logout URL in Auth0, and the Auth0 domain must be in `OAUTH2_PROXY_WHITELIST_DOMAINS`.

## 5. Who enforces what

| Concern | Enforced by | Where |
|---------|-------------|-------|
| TLS, HTTP → HTTPS redirect | NGINX | `gateway.conf.template` |
| Login (Authorization Code + PKCE), callback, state check | oauth2-proxy | `oauth2-proxy.cfg` |
| Session cookie encryption, `Secure`, `HttpOnly`, `SameSite=Lax` | oauth2-proxy | `oauth2-proxy.cfg` |
| Session expiry and token refresh | oauth2-proxy | `COOKIE_EXPIRE`, `COOKIE_REFRESH`, `offline_access` |
| Route needs a session; redirect vs 401 by route type | NGINX | `auth_request`, `error_page` |
| Role gate at the edge (`/admin/`) | oauth2-proxy decides, NGINX acts | `allowed_groups=admin`, `error_page 403` |
| Auth endpoints hidden from clients | NGINX | `internal;` locations |
| Client-supplied identity headers dropped | NGINX | `identity-headers.conf`, `strip-identity.conf` |
| Identity headers set from the verified session | NGINX (values from oauth2-proxy) | `auth_request_set` |
| Access token signature, issuer, audience, expiry | Backend | `express-oauth2-jwt-bearer` |
| Role check on the token (defense in depth) | Backend | `requireAdmin` |
| Roles and users, token content | Auth0 | Action `add-roles-claim`, Default Audience |
| Backend and oauth2-proxy not exposed | Docker Compose | `expose:` only, no `ports:` |
| Secrets out of git | `.gitignore` | `.env`, `certs/` |

## 6. Known limits

See [findings.md](findings.md) for evidence and details: `rd` is not URL-encoded (query strings are truncated on the return trip), roles are only read at login and refresh, and large sessions split across several cookies.
