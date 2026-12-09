# nginx-auth0-gateway

## Goal

`nginx-auth0-gateway` shows that NGINX can serve as the single authentication gateway for backend apps, with Auth0 as the identity provider. Backends stay free of login code.

The prototype is a success when it proves five things:

1. **Login at the edge:** unauthenticated users who hit a protected route are sent to Auth0 to log in, using the OIDC Authorization Code flow, and are returned to the app.
2. **Identity forwarding:** NGINX passes verified user identity (user, email, access token) to backends in headers.
3. **Role-based access:** routes are allowed or denied based on Auth0 roles or claims. A user with the wrong role gets 403.
4. **Session lifecycle:** login, logout, session expiry and token refresh all behave correctly.
5. **Reproducibility:** the whole stack runs locally with one `docker compose up`.

**Out of scope:** production hardening, such as high availability, a shared session store, secrets management and rate limiting. These are written up as findings, not built.

## How it works

```
Browser ──HTTPS :443──► NGINX ──auth_request──► oauth2-proxy ──OIDC──► Auth0
                          │
                          └──proxy + X-Auth-Request-* + Bearer token──► sample backend
```

NGINX terminates TLS and asks oauth2-proxy whether each protected request has a valid session. oauth2-proxy owns the Auth0 login, the encrypted session cookie and token refresh. The backend still validates the access token itself. Only NGINX publishes ports (80 and 443). Details: [docs/architecture.md](docs/architecture.md).

## Prerequisites

| Tool | Notes |
|------|-------|
| Docker Desktop (Compose v2) | Ports **80** and **443** must be free on the host |
| mkcert | Locally trusted TLS certificate (Windows: `winget install FiloSottile.mkcert`; macOS: `brew install mkcert`; Linux: see the [mkcert README](https://github.com/FiloSottile/mkcert#installation)) |
| Git + Git Bash (Windows) | Provides `openssl` and `curl`, and runs the `.sh` scripts. On macOS and Linux the system shell is enough |
| An Auth0 tenant | Free developer tenant; follow [auth0/SETUP.md](auth0/SETUP.md) |
| Node.js LTS (optional) | Only to run the backend outside Docker |
| `hey` (optional) | Latency measurement ([scripts/latency.sh](scripts/latency.sh)) |

## Quick start

1. **Configure Auth0** once, following [auth0/SETUP.md](auth0/SETUP.md): application, API, `admin` role, users `alice` (admin) and `bob` (no role), and the roles Action ([auth0/actions/add-roles.js](auth0/actions/add-roles.js)).
2. **Create the TLS certificate** (installs the mkcert CA; restart your browser afterwards):
   ```sh
   ./scripts/gen-certs.sh
   ```
3. **Create `.env`:**
   ```sh
   cp .env.example .env
   ./scripts/gen-cookie-secret.sh     # paste the output into OAUTH2_PROXY_COOKIE_SECRET
   ```
   Fill in `AUTH0_DOMAIN`, `AUTH0_CLIENT_ID` and `AUTH0_CLIENT_SECRET`. `.env` is git-ignored; never commit it.
4. **Start the stack:**
   ```sh
   docker compose up --build
   ```
5. Open <https://localhost/app/>. You are sent to Auth0, log in, and land back on `/app/`.

On Windows, run the scripts from Git Bash.

The Auth0 setup steps use placeholders such as `<tenant>` and `<username>+alice@gmail.com`; substitute your own tenant and mailbox.

## Routes

| Route | Access | Behaviour |
|-------|--------|-----------|
| `/health` | Public | Backend health check, no session needed |
| `/public/` | Public | Echo with identity headers stripped; used for the latency baseline and spoofing test |
| `/app/` | Any logged-in user | No session → redirect to Auth0 |
| `/admin/` | Role `admin` only | No session → redirect to Auth0; logged in without the role → 403 page |
| `/api/` | Any logged-in user | No session → `401 {"error":"unauthorized"}` (no redirect) |
| `/logout` | Public | Clears the session and ends the Auth0 session, then shows `/signed-out` |
| `/oauth2/*` | oauth2-proxy | Login start, callback and sign-out. The auth subrequest endpoints are internal and return 404 from outside |

Protected routes echo what the backend received: identity headers and the decoded access token claims (never the raw token).

## Session settings

`COOKIE_EXPIRE` (default `10m`) and `COOKIE_REFRESH` (default `2m`) in `.env` are short on purpose so expiry and refresh can be watched. The Auth0 access token lives 5 minutes. Production would use hours.

## Tests

| What | How |
|------|-----|
| Automated checks with curl (public routes, API 401, header spoofing, tampered cookie) | `./tests/smoke.sh` (see the file header for the session-cookie options) |
| Backend token validation (invalid, tampered, expired, wrong role) | [tests/backend-token.sh](tests/backend-token.sh) |
| Browser-driven, timed tests (logout, expiry, refresh, fresh clone) | [tests/manual-checklist.md](tests/manual-checklist.md) |
| Latency of the auth subrequest | [scripts/latency.sh](scripts/latency.sh) |

## Documentation

| Document | Contents |
|----------|----------|
| [docs/PRD.md](docs/PRD.md) | Requirements, goals and test matrix |
| [docs/implementation-plan.md](docs/implementation-plan.md) | Phased build plan and troubleshooting table |
| [docs/architecture.md](docs/architecture.md) | Diagram, login and logout sequences, who enforces what |
| [docs/demo-script.md](docs/demo-script.md) | 10-minute walkthrough |
| [docs/findings.md](docs/findings.md) | Results, gaps, production needs, recommendation |
| [auth0/SETUP.md](auth0/SETUP.md) | Click-by-click Auth0 tenant setup |

## Layout

```
docker-compose.yml        nginx, oauth2-proxy, backend
nginx/                    nginx.conf, templates/gateway.conf.template, snippets/, html/
oauth2-proxy/             oauth2-proxy.cfg (non-secret settings)
backend/                  Node.js + Express sample backend (validates the access token)
auth0/                    tenant setup notes and the post-login Action
scripts/                  certificate, cookie-secret and latency helpers
tests/                    smoke, backend-token and manual tests
```

## Troubleshooting

See §11 of [docs/implementation-plan.md](docs/implementation-plan.md) (certificate warnings, login loops, `invalid_client`, missing roles, oversized headers, logout errors).

## License

Published for showcase and reference only; all rights reserved. See [LICENSE](LICENSE).
