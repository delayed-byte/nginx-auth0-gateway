# Implementation Plan: NGINX + Auth0 Authentication Gateway Prototype

| | |
|---|---|
| **Implements** | [PRD.md](PRD.md) |
| **Last updated** | 2026-12-08 |
| **Estimated effort** | 6 working days (5–7 range from the PRD) |
| **Stack** | NGINX (open source) · oauth2-proxy v7 · Auth0 (free developer tenant) · Node.js LTS + Express · Docker Compose · mkcert |

This plan turns the PRD into ordered, checkable tasks. Each phase lists what to build, the config or code to start from, and how to check that it works before moving on. Requirement IDs (FR-, NFR-) and test IDs (T1–T13) refer to the PRD.

---

## Contents

1. [Target repository layout](#1-target-repository-layout)
2. [Prerequisites](#2-prerequisites)
3. [Phase 0 — Repository setup](#3-phase-0--repository-setup-05-h)
4. [Phase 1 — Auth0 tenant](#4-phase-1--auth0-tenant-05-day)
5. [Phase 2 — Local stack](#5-phase-2--local-stack-1-day)
6. [Phase 3 — Gateway wiring](#6-phase-3--gateway-wiring-1-day)
7. [Phase 4 — Authorization and API protection](#7-phase-4--authorization-and-api-protection-15-days)
8. [Phase 5 — Testing](#8-phase-5--testing-1-day)
9. [Phase 6 — Write-up](#9-phase-6--write-up-05-day)
10. [Schedule](#10-schedule)
11. [Troubleshooting](#11-troubleshooting)
12. [Traceability](#12-traceability)

---

## 1. Target repository layout

```
nginx-auth0-gateway/
├── .env.example                     # every variable, no real values (FR-D3)
├── .gitignore                       # .env, certs/, node_modules/
├── docker-compose.yml               # nginx, oauth2-proxy, backend (FR-D1)
├── README.md                        # setup + goal statement (FR-D5)
├── certs/                           # mkcert output, git-ignored
├── nginx/
│   ├── nginx.conf                   # global settings, log format
│   ├── templates/
│   │   └── gateway.conf.template    # server blocks; env vars substituted at start
│   ├── snippets/
│   │   ├── auth-subrequest.conf     # shared settings for /oauth2/auth* calls
│   │   ├── identity-headers.conf    # copy identity from auth response to backend
│   │   └── strip-identity.conf      # drop client-supplied identity headers
│   └── html/
│       ├── signed-out.html
│       └── errors/403.html
├── oauth2-proxy/
│   └── oauth2-proxy.cfg             # non-secret settings
├── backend/
│   ├── Dockerfile
│   ├── package.json
│   ├── package-lock.json
│   └── src/server.js
├── auth0/
│   ├── SETUP.md                     # click-by-click tenant setup (FR-A7)
│   └── actions/add-roles.js         # post-login Action source (FR-A5)
├── scripts/
│   ├── gen-certs.sh
│   ├── gen-cookie-secret.sh
│   └── latency.sh
├── tests/
│   ├── smoke.sh                     # automated curl checks
│   └── manual-checklist.md          # browser-driven test steps
└── docs/
    ├── PRD.md
    ├── implementation-plan.md
    ├── architecture.md
    ├── demo-script.md
    └── findings.md
```

Scripts are POSIX shell. On Windows, run them from Git Bash.

## 2. Prerequisites

| Tool | Why | Install (Windows) |
|------|-----|-------------------|
| Docker Desktop (Compose v2) | Runs the stack | docker.com |
| mkcert | Locally trusted TLS certificate | `winget install FiloSottile.mkcert` |
| Git + Git Bash | Version control; runs the `.sh` scripts; provides `openssl` and `curl` | `winget install Git.Git` |
| Node.js LTS (optional) | Running the backend outside Docker, generating `package-lock.json` | `winget install OpenJS.NodeJS.LTS` |
| `hey` (optional) | Latency measurement (NFR-2) | `go install github.com/rakyll/hey@latest` or download a release binary |
| Firefox users only: NSS `certutil` | Lets mkcert install its CA into Firefox | Comes with mkcert docs |

Ports **80** and **443** must be free on the host.

---

## 3. Phase 0 — Repository setup (0.5 h)

**Tasks**

- [x] `git init`, add a `.gitignore`:
  ```gitignore
  .env
  certs/
  node_modules/
  *.log
  ```
- [x] Create the folder layout from §1 with empty placeholder files.
- [x] Commit the PRD and this plan.

**Done when:** `git status` is clean and `.env` is ignored (`git check-ignore .env` prints `.env`).

---

## 4. Phase 1 — Auth0 tenant (0.5 day)

Covers FR-A1 to FR-A7. Record every step in `auth0/SETUP.md` as you go, so the tenant can be recreated by hand (FR-A7). Fixed names used throughout:

| Item | Value |
|------|-------|
| API identifier (audience) | `https://api.gateway.local` |
| Roles claim | `https://gateway.example/roles` |
| Role | `admin` |
| Test users | `alice` (has `admin`), `bob` (no role) |

### 1.1 Tenant and application (FR-A1, FR-A2)

- [x] Sign up at auth0.com and create a free developer tenant. Note the domain, e.g. `dev-xxxx.us.auth0.com`.
- [x] **Applications → Create Application → Regular Web Application**, name `nginx-gateway`.
- [x] Settings tab:
  - Allowed Callback URLs: `https://localhost/oauth2/callback`
  - Allowed Logout URLs: `https://localhost/signed-out`
  - Leave Allowed Web Origins and CORS empty (no browser-side JS calls Auth0).
- [x] Credentials tab: Authentication Method **Client Secret (Basic)**. (oauth2-proxy can use either, but Basic avoids `invalid_client` surprises.)
- [x] Advanced Settings → Grant Types: **Authorization Code** and **Refresh Token** enabled.
- [x] Copy the Domain, Client ID and Client Secret into your local `.env` (Phase 2).

### 1.2 API / audience (FR-A3, FR-A6)

- [x] **Applications → APIs → Create API**: name `Gateway API`, identifier `https://api.gateway.local`, signing algorithm **RS256**.
- [x] API Settings:
  - Token Expiration: **300** seconds (short on purpose, so refresh can be tested in T8).
  - **Allow Offline Access: on** (required for refresh tokens, FR-A6).
  - RBAC: optional for this prototype; roles come from the Action in 1.4.
- [x] **Settings (tenant) → API Authorization Settings → Default Audience:** `https://api.gateway.local`.
  oauth2-proxy has no option to send an `audience` parameter to Auth0. Without a default audience, Auth0 issues an *opaque* access token the backend cannot validate. A tenant-wide default is acceptable because this is a dedicated dev tenant; note it in the findings.

### 1.3 Role and users (FR-A4)

- [x] **User Management → Roles → Create Role** `admin`.
- [x] **User Management → Users → Create User** (Username-Password-Authentication): `alice` and `bob`. Use addresses you can receive mail at (e.g. `+alice` / `+bob` aliases of your own mailbox).
- [x] Assign role `admin` to `alice` only.
- [x] **Mark both emails verified.** oauth2-proxy rejects unverified emails by default. Either click the verification emails, or in **Auth0 Management API → API Explorer** get a token and call `PATCH /api/v2/users/{id}` with `{"email_verified": true}`.

### 1.4 Roles claim Action (FR-A5)

- [x] **Actions → Library → Create Action** (trigger: *Login / Post Login*), name `add-roles-claim`. Save the source as `auth0/actions/add-roles.js`:
  ```js
  /**
   * Adds the user's Auth0 roles to the ID token and access token,
   * so oauth2-proxy (ID token) and the backend (access token) can both read them.
   */
  exports.onExecutePostLogin = async (event, api) => {
    const claim = 'https://gateway.example/roles';
    const roles = event.authorization?.roles ?? [];
    api.idToken.setCustomClaim(claim, roles);
    api.accessToken.setCustomClaim(claim, roles);
  };
  ```
- [x] **Deploy** the Action, then **Actions → Triggers → post-login**: drag it into the flow and **Apply**. (Forgetting this is the most common reason roles are missing.)

### 1.5 Machine-to-machine client (FR-Z5, P2 — do only if time allows)

- [x] **Applications → Create Application → Machine to Machine**, name `gateway-m2m`, authorize it for `Gateway API`.

### Verify Phase 1

- [x] In the Application's **Quickstart / Test** or with **Actions → add-roles-claim → Test**, confirm the token contains `https://gateway.example/roles: ["admin"]` for alice. (simulated Action test only; real-token check happens in Phase 3 T3/T5.)
- [x] `curl https://<AUTH0_DOMAIN>/.well-known/openid-configuration` returns JSON whose `issuer` is `https://<AUTH0_DOMAIN>/` (note the trailing slash).

---

## 5. Phase 2 — Local stack (1 day)

Covers FR-G1, FR-D1 to FR-D4, NFR-1, NFR-4.

### 2.1 TLS certificate (FR-G1)

`scripts/gen-certs.sh`:
```sh
#!/usr/bin/env sh
set -eu
mkdir -p certs
mkcert -install
mkcert -cert-file certs/localhost.pem -key-file certs/localhost-key.pem localhost 127.0.0.1 ::1
echo "CA root for curl --cacert: $(mkcert -CAROOT)/rootCA.pem"
```
- [x] Run it once. Restart the browser so it picks up the new CA. (Restart still to do.)

### 2.2 Secrets and `.env` (FR-D3)

`scripts/gen-cookie-secret.sh` (32 random bytes, URL-safe base64, as oauth2-proxy expects):
```sh
#!/usr/bin/env sh
openssl rand -base64 32 | tr -- '+/' '-_'
```

`.env.example` (commit this; copy to `.env` and fill in):
```dotenv
# --- Auth0 ---
AUTH0_DOMAIN=dev-xxxx.us.auth0.com
AUTH0_CLIENT_ID=
AUTH0_CLIENT_SECRET=
AUTH0_AUDIENCE=https://api.gateway.local
ROLES_CLAIM=https://gateway.example/roles

# --- oauth2-proxy session ---
# Generate with scripts/gen-cookie-secret.sh
OAUTH2_PROXY_COOKIE_SECRET=
# Short values for the demo; production would be hours
COOKIE_EXPIRE=10m
COOKIE_REFRESH=2m
```

### 2.3 Sample backend (FR-D2, FR-Z3, FR-Z4)

`backend/package.json`:
```json
{
  "name": "gateway-sample-backend",
  "private": true,
  "type": "module",
  "scripts": { "start": "node src/server.js" },
  "dependencies": {
    "express": "^5.1.0",
    "express-oauth2-jwt-bearer": "^1.6.0"
  }
}
```
Run `npm install` once in `backend/` to create `package-lock.json`, and commit the lock file.

`backend/src/server.js`:
```js
import express from 'express';
import { auth, claimIncludes } from 'express-oauth2-jwt-bearer';

const { AUTH0_DOMAIN, AUTH0_AUDIENCE, ROLES_CLAIM, PORT = 3000 } = process.env;
if (!AUTH0_DOMAIN || !AUTH0_AUDIENCE || !ROLES_CLAIM) {
  throw new Error('AUTH0_DOMAIN, AUTH0_AUDIENCE and ROLES_CLAIM must be set');
}

const app = express();

// Defense in depth (FR-Z3): validate signature, issuer, audience and expiry
// against Auth0's JWKS. Reads the token from "Authorization: Bearer ...".
const checkJwt = auth({
  issuerBaseURL: `https://${AUTH0_DOMAIN}/`,
  audience: AUTH0_AUDIENCE,
});
const requireAdmin = claimIncludes(ROLES_CLAIM, 'admin'); // FR-Z4

// Echo what the backend received. Never echo the raw token.
const echo = (req, res) => {
  const p = req.auth?.payload;
  res.json({
    path: req.originalUrl,
    headers: {
      user: req.get('x-auth-request-user') ?? null,
      email: req.get('x-auth-request-email') ?? null,
      groups: req.get('x-auth-request-groups') ?? null,
    },
    token: p
      ? {
          sub: p.sub,
          aud: p.aud,
          roles: p[ROLES_CLAIM] ?? [],
          issuedAt: new Date(p.iat * 1000).toISOString(),
          expiresAt: new Date(p.exp * 1000).toISOString(),
        }
      : null,
  });
};

app.get('/health', (_req, res) => res.json({ status: 'ok' }));
app.use('/public', echo);                          // unauthenticated baseline
app.use('/app', checkJwt, echo);                   // any logged-in user
app.use('/api', checkJwt, echo);                   // API clients via the gateway
app.use('/admin', checkJwt, requireAdmin, echo);   // admin role only
app.use('/m2m', checkJwt, echo);                   // P2: direct bearer tokens

// express-oauth2-jwt-bearer errors carry .status (401/403)
app.use((err, _req, res, _next) => {
  res.status(err.status ?? 500).json({ error: err.code ?? 'server_error', message: err.message });
});

app.listen(PORT, () => console.log(`backend listening on :${PORT}`));
```

`backend/Dockerfile`:
```dockerfile
FROM node:24-alpine
WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev
COPY src ./src
USER node
EXPOSE 3000
CMD ["node", "src/server.js"]
```

### 2.4 oauth2-proxy configuration

`oauth2-proxy/oauth2-proxy.cfg` (non-secret settings; secrets and tenant-specific values come from env vars in Compose):
```toml
provider              = "oidc"
provider_display_name = "Auth0"
http_address          = "0.0.0.0:4180"
redirect_url          = "https://localhost/oauth2/callback"
scope                 = "openid profile email offline_access"   # offline_access => refresh token
code_challenge_method = "S256"                                   # PKCE
email_domains         = ["*"]
upstreams             = ["static://202"]   # auth-only mode: NGINX does the proxying
reverse_proxy         = true               # trust X-Forwarded-* from NGINX
skip_provider_button  = true               # go straight to Auth0

# Identity headers on /oauth2/auth responses (FR-G5)
set_xauthrequest  = true
pass_access_token = true

# Session cookie (FR-S1)
cookie_name     = "_oauth2_proxy"
cookie_secure   = true
cookie_httponly = true
cookie_samesite = "lax"
```

### 2.5 Docker Compose (FR-D1, FR-D4)

`docker-compose.yml`:
```yaml
name: nginx-auth0-gateway

services:
  nginx:
    image: nginx:1.28-alpine            # pin to the current stable tag
    ports:
      - "80:80"
      - "443:443"                       # the ONLY published ports (FR-D4)
    environment:
      AUTH0_DOMAIN: ${AUTH0_DOMAIN}
      AUTH0_CLIENT_ID: ${AUTH0_CLIENT_ID}
    volumes:
      - ./nginx/nginx.conf:/etc/nginx/nginx.conf:ro
      - ./nginx/templates:/etc/nginx/templates:ro   # envsubst -> /etc/nginx/conf.d
      - ./nginx/snippets:/etc/nginx/snippets:ro
      - ./nginx/empty.conf:/etc/nginx/conf.d/default.conf:ro   # hide the image's stock server block (findings 3.1)
      - ./nginx/html:/usr/share/nginx/html:ro
      - ./certs:/etc/nginx/certs:ro
    depends_on: [oauth2-proxy, backend]

  oauth2-proxy:
    image: quay.io/oauth2-proxy/oauth2-proxy:v7.9.0   # pin the latest v7.x release
    command: ["--config=/etc/oauth2-proxy/oauth2-proxy.cfg"]
    restart: on-failure                 # discovery runs once at start-up (findings 3.2)
    environment:
      OAUTH2_PROXY_OIDC_ISSUER_URL: https://${AUTH0_DOMAIN}/
      OAUTH2_PROXY_CLIENT_ID: ${AUTH0_CLIENT_ID}
      OAUTH2_PROXY_CLIENT_SECRET: ${AUTH0_CLIENT_SECRET}
      OAUTH2_PROXY_COOKIE_SECRET: ${OAUTH2_PROXY_COOKIE_SECRET}
      OAUTH2_PROXY_COOKIE_EXPIRE: ${COOKIE_EXPIRE}
      OAUTH2_PROXY_COOKIE_REFRESH: ${COOKIE_REFRESH}
      OAUTH2_PROXY_OIDC_GROUPS_CLAIM: ${ROLES_CLAIM}
      OAUTH2_PROXY_WHITELIST_DOMAINS: ${AUTH0_DOMAIN}   # allows logout redirect to Auth0
    volumes:
      - ./oauth2-proxy/oauth2-proxy.cfg:/etc/oauth2-proxy/oauth2-proxy.cfg:ro
    expose: ["4180"]

  backend:
    build: ./backend
    environment:
      AUTH0_DOMAIN: ${AUTH0_DOMAIN}
      AUTH0_AUDIENCE: ${AUTH0_AUDIENCE}
      ROLES_CLAIM: ${ROLES_CLAIM}
    expose: ["3000"]                    # internal network only
```

### 2.6 Minimal NGINX to bring the stack up

Start with only TLS, `/health` and the HTTP→HTTPS redirect; Phase 3 adds the rest. `nginx/nginx.conf`:
```nginx
user  nginx;
worker_processes  auto;
error_log  /var/log/nginx/error.log notice;
pid        /run/nginx.pid;

events { worker_connections 1024; }

http {
    include       /etc/nginx/mime.types;
    default_type  application/octet-stream;
    sendfile      on;
    server_tokens off;

    # NFR-3: who made the request, and how long auth and backend took
    log_format gateway '$remote_addr user=$auth_user [$time_local] "$request" '
                       '$status $body_bytes_sent rt=$request_time '
                       'urt="$upstream_response_time" ua="$http_user_agent"';

    include /etc/nginx/conf.d/*.conf;
}
```

### Verify Phase 2

- [x] `docker compose up --build` — all three containers stay up (`docker compose ps`).
- [x] `https://localhost/health` in the browser: `{"status":"ok"}`, no certificate warning.
- [x] `http://localhost/health` redirects to HTTPS.
- [x] `curl http://localhost:3000/health` from the host **fails** (connection refused) — T12.
- [x] `docker compose logs oauth2-proxy` shows it loaded the OIDC discovery document from Auth0 without errors.

---

## 6. Phase 3 — Gateway wiring (1 day)

Covers FR-G2 to FR-G7, FR-S1, FR-S2.

### 3.1 Shared snippets

`nginx/snippets/auth-subrequest.conf` — settings for every call to oauth2-proxy's auth endpoint:
```nginx
internal;                                 # never reachable from outside
proxy_pass_request_body off;              # auth needs headers only
proxy_set_header Content-Length   "";
proxy_set_header Host             $host;
proxy_set_header X-Real-IP        $remote_addr;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Forwarded-Uri  $request_uri;
```

`nginx/snippets/identity-headers.conf` — included in every protected location (FR-G5, FR-G6):
```nginx
# Copy identity from the auth subrequest's response
auth_request_set $auth_user   $upstream_http_x_auth_request_user;
auth_request_set $auth_email  $upstream_http_x_auth_request_email;
auth_request_set $auth_groups $upstream_http_x_auth_request_groups;
auth_request_set $auth_token  $upstream_http_x_auth_request_access_token;

# Pass refreshed session cookies back to the browser (needed for FR-S4)
auth_request_set $auth_cookie $upstream_http_set_cookie;
add_header Set-Cookie $auth_cookie;

# proxy_set_header REPLACES any same-named header the client sent,
# so client-supplied identity never reaches the backend (FR-G6).
proxy_set_header X-Auth-Request-User         $auth_user;
proxy_set_header X-Auth-Request-Email        $auth_email;
proxy_set_header X-Auth-Request-Groups       $auth_groups;
proxy_set_header X-Auth-Request-Access-Token "";   # token goes only in Authorization
proxy_set_header Authorization               "Bearer $auth_token";

proxy_set_header Host              $host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-Proto $scheme;
```

`nginx/snippets/strip-identity.conf` — for public routes (an empty value means NGINX drops the header):
```nginx
proxy_set_header X-Auth-Request-User         "";
proxy_set_header X-Auth-Request-Email        "";
proxy_set_header X-Auth-Request-Groups       "";
proxy_set_header X-Auth-Request-Access-Token "";
proxy_set_header Authorization               "";
proxy_set_header Host              $host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-Proto $scheme;
```

> NGINX gotcha: `proxy_set_header` and `add_header` are inherited from the parent block only if the child block defines none of its own. That is why every location includes a full snippet rather than relying on server-level headers.

### 3.2 Server configuration

`nginx/templates/gateway.conf.template`. The NGINX image runs `envsubst` on this at start-up, replacing only variables that exist in the container's environment (`AUTH0_DOMAIN`, `AUTH0_CLIENT_ID`); NGINX variables such as `$host` are left alone.

```nginx
server {
    listen 80;
    server_name localhost;
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    http2 on;
    server_name localhost;

    ssl_certificate     /etc/nginx/certs/localhost.pem;
    ssl_certificate_key /etc/nginx/certs/localhost-key.pem;

    # oauth2-proxy cookies and response headers can be large
    large_client_header_buffers 4 32k;
    proxy_buffer_size           32k;
    proxy_buffers               8 32k;

    set $auth_user "-";
    access_log /var/log/nginx/access.log gateway;

    # ---------- oauth2-proxy: start, callback, sign_out (FR-G2) ----------
    location /oauth2/ {
        proxy_pass http://oauth2-proxy:4180;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Uri   $request_uri;
    }

    # ---------- auth subrequests (internal) ----------
    location = /oauth2/auth {
        include /etc/nginx/snippets/auth-subrequest.conf;
        proxy_pass http://oauth2-proxy:4180;
    }
    location = /oauth2/auth_admin {                       # FR-Z1 (Phase 4)
        include /etc/nginx/snippets/auth-subrequest.conf;
        proxy_pass http://oauth2-proxy:4180/oauth2/auth?allowed_groups=admin;
    }

    # ---------- what happens when auth fails ----------
    location @login {                                     # FR-G3: browser -> login
        return 302 /oauth2/start?rd=$request_uri;
    }
    location @api_unauthorized {                          # FR-G7: API -> JSON 401
        default_type application/json;
        return 401 '{"error":"unauthorized"}';
    }
    location /errors/ {                                   # FR-Z2: readable 403
        internal;
        root /usr/share/nginx/html;
    }

    # ---------- protected routes ----------
    location /app/ {
        auth_request /oauth2/auth;
        error_page 401 = @login;
        include /etc/nginx/snippets/identity-headers.conf;
        proxy_pass http://backend:3000;
    }

    location /admin/ {                                    # Phase 4
        auth_request /oauth2/auth_admin;
        error_page 401 = @login;
        error_page 403 /errors/403.html;
        include /etc/nginx/snippets/identity-headers.conf;
        proxy_pass http://backend:3000;
    }

    location /api/ {
        auth_request /oauth2/auth;
        error_page 401 = @api_unauthorized;
        include /etc/nginx/snippets/identity-headers.conf;
        proxy_pass http://backend:3000;
    }

    # ---------- public routes (FR-G4) ----------
    location = /health {
        include /etc/nginx/snippets/strip-identity.conf;
        proxy_pass http://backend:3000;
    }
    location /public/ {                                   # latency baseline + spoofing test
        include /etc/nginx/snippets/strip-identity.conf;
        proxy_pass http://backend:3000;
    }
    location = /signed-out {
        root /usr/share/nginx/html;
        try_files /signed-out.html =404;
    }

    # ---------- logout (FR-S2) ----------
    # 1) oauth2-proxy clears its cookie, 2) redirects to Auth0 /v2/logout to end
    #    the Auth0 session, 3) Auth0 returns the browser to /signed-out.
    # rd is URL-encoded once; returnTo inside it is encoded twice.
    location = /logout {
        return 302 /oauth2/sign_out?rd=https%3A%2F%2F${AUTH0_DOMAIN}%2Fv2%2Flogout%3Fclient_id%3D${AUTH0_CLIENT_ID}%26returnTo%3Dhttps%253A%252F%252Flocalhost%252Fsigned-out;
    }

    location = / { return 302 /app/; }
    location /   { return 404; }
}
```

Known limitation, record in findings: `rd=$request_uri` is not URL-encoded, so a protected URL with more than one query parameter loses everything after the first `&` on the return trip. Open-source NGINX has no built-in URL encoder; it would need njs or Lua.

### 3.3 Static pages

- [x] `nginx/html/signed-out.html` — "You have been signed out" plus a link to `/app/`.
- [x] `nginx/html/errors/403.html` — "You don't have access to this page", a link to `/app/` and to `/logout` (to switch user).

### Verify Phase 3

- [x] `docker compose exec nginx nginx -t` passes; `docker compose exec nginx cat /etc/nginx/conf.d/gateway.conf` shows the real Auth0 domain in the logout line.
- [x] **T1:** `/health` → 200 without a session.
- [x] **T2:** fresh private window, `https://localhost/app/` → Auth0 login page.
- [x] **T3:** log in as bob → back on `/app/`; JSON shows `headers.user`, `headers.email` and a `token` block with `aud` = `https://api.gateway.local`.
- [x] `https://localhost/api/` in a fresh private window (or `curl`) → `401 {"error":"unauthorized"}`, no redirect (FR-G7).
- [x] `https://localhost/oauth2/auth` from the browser → 404 (internal only).
- [x] **T6:** `/logout` → Auth0 → `/signed-out`. Then `/app/` asks for the password again (not a silent login).
- [x] Access log lines show `user=<auth0 user id>` on protected routes (NFR-3).

---

## 7. Phase 4 — Authorization and API protection (1.5 days)

Covers FR-Z1 to FR-Z5. Most of the config already exists from Phase 3; this phase proves it and hardens the edges.

### 4.1 Role-gated route at the gateway (FR-Z1, FR-Z2)

- `/admin/` uses the `/oauth2/auth_admin` subrequest, which calls oauth2-proxy's `/oauth2/auth?allowed_groups=admin`. oauth2-proxy reads groups from the claim set by `OAUTH2_PROXY_OIDC_GROUPS_CLAIM` and returns **401** (no session), **403** (session, wrong role) or **202** (allowed).
- To add another role-gated area later: add one `location = /oauth2/auth_<role>` and one protected location. Nothing changes in oauth2-proxy.

Tasks:
- [x] As **bob** → `/admin/` → 403 page (T4).
- [x] As **alice** → `/admin/` → 200; `token.roles` contains `admin`; `headers.groups` contains `admin` (T5).
- [x] (Not needed: alice got 200.) If alice gets 403: check `docker compose logs oauth2-proxy` for the groups it extracted, and that the Action is in the post-login flow (§11).
- [x] Note: roles are read at login. Assigning a role in Auth0 takes effect only after the user logs in again (or after the next token refresh). Record in findings.

### 4.2 Backend token validation (FR-Z3, FR-Z4)

Already in `server.js`. Prove it works independently of NGINX by calling the backend directly on the internal Docker network:

```sh
# Run a throw-away curl container on the Compose network
NET=nginx-auth0-gateway_default
docker run --rm --network $NET curlimages/curl -s http://backend:3000/app/                      # 401: no token
docker run --rm --network $NET curlimages/curl -s -H "Authorization: Bearer garbage" \
  http://backend:3000/app/                                                                      # 401: invalid token
```

- [x] For an *expired* token: copy a real access token (e.g. log it temporarily, or get one via the Auth0 dashboard's API **Test** tab), wait for it to expire (5 min), then call `/app/` with it → 401 `invalid_token` (T11).
- [x] For a *tampered* token: change one character in the payload part → 401.
- [x] Bob's valid token on `/admin/` directly at the backend → 403 from `requireAdmin` (proves the backend enforces roles even if NGINX is misconfigured).

### 4.3 Machine-to-machine route (FR-Z5, P2 — optional)

Simplest approach: NGINX passes the client's `Authorization` header through and the backend validates it (no oauth2-proxy, because M2M tokens have no browser session and no email).

```nginx
location /m2m/ {
    proxy_set_header X-Auth-Request-User   "";
    proxy_set_header X-Auth-Request-Email  "";
    proxy_set_header X-Auth-Request-Groups "";
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    # Authorization header passes through unchanged
    proxy_pass http://backend:3000;
}
```

Test:
```sh
TOKEN=$(curl -s https://$AUTH0_DOMAIN/oauth/token -H 'content-type: application/json' \
  -d '{"client_id":"<m2m id>","client_secret":"<m2m secret>","audience":"https://api.gateway.local","grant_type":"client_credentials"}' \
  | sed -E 's/.*"access_token":"([^"]+)".*/\1/')
curl --cacert "$(mkcert -CAROOT)/rootCA.pem" -H "Authorization: Bearer $TOKEN" https://localhost/m2m/
```

Trade-off for findings: here the gateway does not enforce anything on `/m2m/`. The alternative is oauth2-proxy's `skip_jwt_bearer_tokens` + `extra_jwt_issuers`, which lets the gateway validate bearer tokens too but needs extra claim mapping for tokens without email.

### Verify Phase 4

- [x] T4, T5 and T11 pass.
- [x] Backend rejects requests without a valid token even when called directly.

---

## 8. Phase 5 — Testing (1 day)

Covers the full PRD test matrix (§9 of the PRD), NFR-2 and the session lifecycle (FR-S3 to FR-S5).

### 5.1 Automated smoke tests — `tests/smoke.sh`

Runs without a browser. Pass a session cookie copied from the browser (DevTools → Application → Cookies → `_oauth2_proxy`) to enable the logged-in checks.

```sh
#!/usr/bin/env sh
# Usage: COOKIE='<value of _oauth2_proxy>' ./tests/smoke.sh
set -u
BASE=https://localhost
CA="$(mkcert -CAROOT)/rootCA.pem"
C="curl -s -o /dev/null -w %{http_code} --cacert $CA"
fail=0
check() { # name expected actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (expected $2, got $3)"; fail=1; fi
}

check "T1 health public"            200 "$($C $BASE/health)"
check "T2 app redirects to login"   302 "$($C $BASE/app/)"
check "FR-G7 api returns 401"       401 "$($C $BASE/api/)"
check "oauth2/auth is internal"     404 "$($C $BASE/oauth2/auth)"
check "T12 backend not exposed"     000 "$(curl -s -o /dev/null -w %{http_code} --max-time 3 http://localhost:3000/health)"

# T10 (public route): spoofed identity must be stripped
body=$(curl -s --cacert "$CA" -H 'X-Auth-Request-User: attacker' $BASE/public/)
echo "$body" | grep -q attacker && { echo "FAIL T10 public spoof"; fail=1; } || echo "PASS T10 public spoof"

if [ -n "${COOKIE:-}" ]; then
  CK="Cookie: _oauth2_proxy=$COOKIE"
  check "T3 app with session"       200 "$($C -H "$CK" $BASE/app/)"
  # T9: tampered cookie (flip the last character)
  BAD="$(printf '%s' "$COOKIE" | sed 's/.$/x/')"
  check "T9 tampered cookie"        302 "$($C -H "Cookie: _oauth2_proxy=$BAD" $BASE/app/)"
  # T10 (protected route): spoofed header replaced by the real identity
  body=$(curl -s --cacert "$CA" -H "$CK" -H 'X-Auth-Request-User: attacker' $BASE/app/)
  echo "$body" | grep -q attacker && { echo "FAIL T10 protected spoof"; fail=1; } || echo "PASS T10 protected spoof"
fi
exit $fail
```

If the cookie is split into `_oauth2_proxy_0`, `_oauth2_proxy_1` (large sessions), pass the whole `Cookie` header instead; see §11.

### 5.2 Manual checklist — `tests/manual-checklist.md`

Browser-driven tests with timings. Use a private window per test and record pass/fail, date and notes.

| Test | Steps | Expected |
|------|-------|----------|
| T3 | Log in as bob at `/app/` | Back at `/app/`; JSON shows bob's user, email, token |
| T4 | As bob, open `/admin/` | 403 page |
| T5 | Log out, log in as alice, open `/admin/` | 200, roles include `admin` |
| T6 | `/logout`, then `/app/` | Auth0 asks for the password again |
| T7 | Log in, then **stay idle** longer than `COOKIE_EXPIRE` (10 min), reload `/app/` | Redirected to Auth0 |
| T8 | Log in; note `token.issuedAt`. Reload at ~3 min and again at ~6 min (past the 5-min token lifetime, inside the 10-min cookie) | 3 min: `issuedAt` has changed (refresh happened). 6 min: still 200 with a valid token |
| T13 | Fresh clone into a new folder, copy `.env`, run `gen-certs.sh`, `docker compose up --build` | T1–T3 pass within 30 min of starting (FR-D5) |

While running T7 and T8, note whether `COOKIE_EXPIRE` behaves as an idle timeout or an absolute limit (each refresh re-issues the cookie). Record the answer in findings.

### 5.3 Latency — `scripts/latency.sh` (NFR-2)

Compare the same backend handler with and without the auth subrequest:
```sh
#!/usr/bin/env sh
# Usage: COOKIE='<value>' ./scripts/latency.sh
CA="$(mkcert -CAROOT)/rootCA.pem"
for path in /public/ /app/; do
  echo "== $path"
  hey -n 2000 -c 20 -H "Cookie: _oauth2_proxy=$COOKIE" "https://localhost$path" | grep -E 'Average|50%|95%|Status'
done
```
`hey` does not take a CA file; if it rejects the certificate, run it from inside the Docker network against `http://nginx` on a temporary plain-HTTP test port, or use curl's `-w %{time_total}` in a loop. Record p50 and p95 for both paths; the difference is the auth overhead.

### Verify Phase 5

- [ ] `tests/smoke.sh` exits 0 (with and without `COOKIE`).
- [ ] Manual checklist complete; T1–T7 and T9–T13 pass, T8 passes (FR-S4).
- [ ] Latency numbers recorded.

---

## 9. Phase 6 — Write-up (0.5 day)

- [x] **README.md:** goal statement (from the original notes), prerequisites, quick start (`gen-certs.sh` → `.env` → `docker compose up --build`), route table (`/app`, `/admin`, `/api`, `/public`, `/health`, `/logout`), link to `auth0/SETUP.md` and the docs.
- [x] **docs/architecture.md:** diagram from PRD §6.2 refined with real ports and paths; the login and logout sequences; a table of which component enforces what.
- [x] **docs/demo-script.md:** a 10-minute walkthrough — health check, login as bob, `/admin` 403, logout, login as alice, `/admin` 200, show the backend's decoded token, show the access log, tampered cookie.
- [x] **docs/findings.md:** use the structure below.

`docs/findings.md` outline:
1. **Result per goal** (G1–G5): proven / partly / not, with evidence (test IDs).
2. **Latency:** p50/p95 table, `/public/` vs `/app/`.
3. **Gaps found:** e.g. query-string loss on `rd`, tenant-wide default audience, roles only refreshed at login/refresh, idle vs absolute session expiry, `/m2m/` not enforced at the gateway, cookie size.
4. **Production needs:** HA for NGINX and oauth2-proxy, Redis session store, secrets management and rotation (client secret, cookie secret), rate limiting on `/oauth2/`, real certificates, monitoring of auth failures.
5. **NGINX Plus comparison:** what the native OIDC module (R34+) would replace (oauth2-proxy container, logout handling) and whether it is worth the licence.
6. **Recommendation:** adopt / adopt with changes / reject.

---

## 10. Schedule

| Day | Morning | Afternoon | End-of-day check |
|-----|---------|-----------|------------------|
| 1 | Phase 0; Phase 1 (Auth0 tenant, app, API, users, Action) | Phase 2.1–2.3 (certs, `.env`, backend) | Auth0 tokens contain roles; backend runs locally |
| 2 | Phase 2.4–2.6 (oauth2-proxy, Compose, minimal NGINX) | Phase 3.1–3.2 (snippets, full server config) | `/health` over HTTPS; T12 passes |
| 3 | Phase 3 verification: login, identity headers, API 401 | Logout, static pages, access log | T1–T3, T6 pass |
| 4 | Phase 4.1 (`/admin` role gating) | Phase 4.2 (backend validation, expired/tampered tokens) | T4, T5, T11 pass |
| 5 | Phase 5.1 smoke tests; 5.2 manual checklist (T7, T8 need wall-clock time — run them while doing other work) | Phase 5.3 latency; T13 fresh-clone test; optional 4.3 M2M | Full matrix recorded |
| 6 | Phase 6 write-up | Buffer for fixes | Deliverables complete |

**Critical path:** Auth0 setup (Day 1) blocks everything that logs in. If the Action or default audience is wrong, Phase 3 stalls, so verify Phase 1 carefully before moving on.

---

## 11. Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Browser certificate warning | mkcert CA not trusted yet | `mkcert -install`, restart the browser (Firefox needs NSS) |
| Login loops back to Auth0 forever | Cookie not stored: not HTTPS, or `Set-Cookie` too large | Use `https://localhost`; check DevTools → Cookies; raise buffers; see "cookie split" below |
| `invalid_client` in oauth2-proxy log on callback | Token endpoint auth method mismatch, or wrong secret | Set the app to Client Secret (Basic); re-copy the secret |
| `email not verified` / 500 after login | Test user's email unverified | Mark verified (§4, step 1.3) |
| Backend 401 `invalid_token`, token looks short / not a JWT | Access token is opaque: no audience requested | Set tenant **Default Audience** (§4, step 1.2) |
| Backend 401 `invalid issuer` | Issuer missing trailing slash | Use `https://<domain>/` everywhere |
| Alice gets 403 on `/admin/` | Action not deployed or not in the post-login flow; claim name mismatch; role not assigned; old session | Check flow; compare `ROLES_CLAIM` with the Action; log out and in again |
| 502 from `/app/` with "upstream sent too big header" in the NGINX error log | Large auth response headers | Increase `proxy_buffer_size` / `proxy_buffers` |
| Cookie appears as `_oauth2_proxy_0`, `_oauth2_proxy_1` | Session (ID + access + refresh tokens) > 4 KB, split by oauth2-proxy | Works in the browser; pass the full `Cookie` header in scripts. Refresh may not propagate both parts through `auth_request_set` — production fix is the Redis session store (finding) |
| Session never refreshes, backend 401 after 5 min | No refresh token: `offline_access` missing or Allow Offline Access off | Check scope in `oauth2-proxy.cfg` and the API setting |
| Logout returns to Auth0 error page | `returnTo` not in Allowed Logout URLs, or encoding wrong | Must exactly match `https://localhost/signed-out` |
| oauth2-proxy refuses the logout redirect | Auth0 domain not whitelisted | Check `OAUTH2_PROXY_WHITELIST_DOMAINS` |
| `${AUTH0_DOMAIN}` appears literally in the generated config | Env var not passed to the NGINX container | Check the `environment:` block and `.env` |

---

## 12. Traceability

| Requirement | Implemented in | Verified by |
|-------------|----------------|-------------|
| FR-A1–A4, A6, A7 | Phase 1, `auth0/SETUP.md` | Phase 1 checks |
| FR-A5 | `auth0/actions/add-roles.js` | T5 |
| FR-G1 | `gen-certs.sh`, `gateway.conf.template` | Phase 2 checks |
| FR-G2, G3 | `location /oauth2/`, `@login` | T2, T3 |
| FR-G4 | `location = /health` | T1 |
| FR-G5 | `identity-headers.conf` | T3 |
| FR-G6 | `identity-headers.conf`, `strip-identity.conf` | T10 |
| FR-G7 | `@api_unauthorized` | smoke test |
| FR-Z1, Z2 | `/oauth2/auth_admin`, `/admin/`, `403.html` | T4, T5 |
| FR-Z3, Z4 | `backend/src/server.js` | T11, §4.2 |
| FR-Z5 | `/m2m/` (optional) | §4.3 |
| FR-S1 | `oauth2-proxy.cfg` cookie settings | DevTools cookie flags, T9 |
| FR-S2 | `location = /logout` | T6 |
| FR-S3, S5 | `COOKIE_EXPIRE` / `COOKIE_REFRESH` in `.env` | T7 |
| FR-S4 | `offline_access`, `cookie_refresh`, `Set-Cookie` passthrough | T8 |
| FR-D1–D4 | `docker-compose.yml`, `.env.example`, backend | T12, T13 |
| FR-D5 | README | T13 |
| NFR-1 | `.gitignore`, cookie flags, TLS | T9, T10 |
| NFR-2 | `scripts/latency.sh` | findings |
| NFR-3 | `log_format gateway` | Phase 3 checks |
