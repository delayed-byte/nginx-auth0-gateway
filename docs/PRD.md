# PRD: NGINX + Auth0 Authentication Gateway Prototype

| | |
|---|---|
| **Project** | `nginx-auth0-gateway` |
| **Status** | Draft |
| **Last updated** | 2026-12-08 |
| **Owner** | TBD |
| **Estimated effort** | 5–7 working days |
| **Source** | [initial-thoughts.md](initial-thoughts.md) |
| **Implementation plan** | [implementation-plan.md](implementation-plan.md) |

---

## 1. Summary

This prototype shows that NGINX can act as the single authentication gateway for backend applications, with Auth0 as the identity provider. NGINX handles login, sessions and route-level authorization. Backends receive verified identity in request headers and contain no login code.

## 2. Why

Each service currently has to implement authentication on its own, or would have to. The prototype gives us the evidence to decide whether to **centralize authentication at the gateway** instead. It should answer:

- Does the gateway pattern cover our login, authorization and session needs?
- What does it cost in complexity and latency?
- What would it take to run in production?

## 3. Goals and success criteria

The prototype succeeds when it proves all five of the following:

| # | Goal | Proven when |
|---|------|-------------|
| G1 | **Login at the edge** | An unauthenticated user who requests a protected route is redirected to Auth0, logs in using the OIDC Authorization Code flow, and is returned to the route they asked for. |
| G2 | **Identity forwarding** | The backend receives the verified user ID, email and access token in request headers, and never has to call Auth0 to get them. |
| G3 | **Role-based access** | Routes are allowed or denied based on Auth0 roles or claims. A logged-in user without the required role gets `403`. |
| G4 | **Session lifecycle** | Login, logout, session expiry and token refresh all behave as specified in §7.4. |
| G5 | **Reproducibility** | A new developer can run the whole stack locally with one `docker compose up`, after filling in `.env`. |

## 4. Non-goals

These are out of scope for the build. They are investigated and **written up as findings** (§12), not implemented:

- High availability and horizontal scaling of NGINX or oauth2-proxy
- A shared session store such as Redis
- Secrets management (Vault, cloud secret managers); the prototype uses a local `.env` file
- Rate limiting and bot protection
- Production TLS certificates and certificate rotation
- Multi-tenant or multi-IdP support
- A user-facing UI beyond what is needed to demonstrate the flows

## 5. Users and stakeholders

| Persona | Need |
|---------|------|
| **End user** | Logs in once and reaches the apps they are entitled to, with clear errors when they are not. |
| **Backend developer** | Reads the user's identity from headers. Writes no OIDC code. |
| **Platform / infra engineer** | Configures auth policy for every route in one place. Can reason about and operate the gateway. |
| **Machine-to-machine client** *(optional)* | Calls an API route with a bearer token instead of a browser session. |
| **Decision makers** | Get a clear recommendation, plus the gaps and production costs. |

## 6. Solution approach

### 6.1 Integration path (decision)

| Option | Summary | Verdict |
|--------|---------|---------|
| **Open-source NGINX + oauth2-proxy** | NGINX routes traffic and uses `auth_request` to hand authentication to oauth2-proxy, which talks to Auth0. | **Chosen.** Free, widely used, and the same shape a production deployment would take. |
| NGINX Plus OIDC module | Native OIDC module (first shipped in NGINX Plus R34; R35 added RP-initiated logout and UserInfo; R36 added front-channel logout). | Deferred. Revisit if we buy an NGINX Plus subscription. |
| OpenResty + lua-resty-openidc | OIDC implemented in Lua inside NGINX. | Not chosen. More custom code to maintain. |

### 6.2 Architecture

```
                         ┌──────────────────────┐
                         │        Auth0         │
                         │  (OIDC provider,     │
                         │   users, roles)      │
                         └──────────▲───────────┘
                                    │ OIDC (code flow, token, JWKS)
                                    │
 Browser ──HTTPS──► ┌───────────────┴──┐  auth_request  ┌──────────────┐
                    │      NGINX       │ ─────────────► │ oauth2-proxy │
                    │  (TLS, routing,  │ ◄───────────── │  (session,   │
                    │   auth gating)   │  202/401/403   │  token mgmt) │
                    └────────┬─────────┘  + identity    └──────────────┘
                             │ proxied request
                             │ + X-Auth-Request-* headers
                             ▼
                    ┌──────────────────┐
                    │  Sample backend  │  validates access token
                    │  (internal only) │  against Auth0 JWKS
                    └──────────────────┘
```

All three services run in one Docker Compose project. Only NGINX publishes a port to the host. The backend and oauth2-proxy are reachable only on the internal Docker network.

### 6.3 Request flow (protected route)

1. The browser requests `https://localhost/app/...`.
2. NGINX makes an `auth_request` subrequest to `/oauth2/auth`.
3. With no valid session, oauth2-proxy returns `401`. NGINX redirects to `/oauth2/start?rd=<original URL>`.
4. oauth2-proxy redirects to Auth0. The user logs in. Auth0 redirects to `/oauth2/callback`.
5. oauth2-proxy exchanges the code for tokens, sets an encrypted session cookie, and redirects to the original URL.
6. On the retry, `/oauth2/auth` returns `202` with identity headers. NGINX copies them with `auth_request_set` and proxies the request to the backend.

## 7. Functional requirements

Priority: **P0** must have for success, **P1** should have, **P2** nice to have.

### 7.1 Auth0 configuration

| ID | Requirement | Priority |
|----|-------------|----------|
| FR-A1 | A free Auth0 developer tenant, created and owned by the project owner, with a **Regular Web Application** for the gateway. | P0 |
| FR-A2 | Allowed callback URL `https://localhost/oauth2/callback` and allowed logout URL `https://localhost/` (or a dedicated signed-out page). | P0 |
| FR-A3 | An Auth0 **API** (audience) so that access tokens are issued as JWTs the backend can validate. | P0 |
| FR-A4 | At least one role (for example `admin`) and two test users: one with the role, one without. | P0 |
| FR-A5 | An Auth0 Action (post-login) that adds the user's roles to the ID and access tokens as a namespaced custom claim (for example `https://gateway.example/roles`). Auth0 does not include roles in tokens by default. | P0 |
| FR-A6 | **Allow Offline Access** enabled on the API, so that oauth2-proxy can request `offline_access` and receive a refresh token. | P1 |
| FR-A7 | Auth0 setup steps documented well enough to recreate the tenant by hand. Scripting it (Auth0 CLI or Terraform) is P2. | P0 |

### 7.2 Gateway: authentication and routing

| ID | Requirement | Priority |
|----|-------------|----------|
| FR-G1 | NGINX terminates TLS on `https://localhost` using a locally trusted certificate (mkcert). HTTP redirects to HTTPS. | P0 |
| FR-G2 | `location /oauth2/` proxies to oauth2-proxy (start, callback, sign-out, auth endpoints). | P0 |
| FR-G3 | Protected locations use `auth_request /oauth2/auth;`. A `401` redirects the browser to `/oauth2/start` and keeps the original URL as the return target. | P0 |
| FR-G4 | `GET /health` is public and returns `200` without authentication. | P0 |
| FR-G5 | NGINX forwards identity to the backend using `auth_request_set`: `X-Auth-Request-User`, `X-Auth-Request-Email` and the access token (`X-Auth-Request-Access-Token` or `Authorization: Bearer`). | P0 |
| FR-G6 | NGINX **removes** any client-supplied `X-Auth-Request-*` and `Authorization` headers on protected routes before setting its own, so a client cannot spoof identity. | P0 |
| FR-G7 | Requests to the API path (for example `/api/`) that fail authentication get `401` JSON instead of a redirect to login. | P1 |

### 7.3 Authorization

| ID | Requirement | Priority |
|----|-------------|----------|
| FR-Z1 | At least one route (for example `/admin/`) is limited to users with the `admin` role, enforced at the gateway using oauth2-proxy's groups claim (`--oidc-groups-claim` with `--allowed-group`) or an equivalent check. | P0 |
| FR-Z2 | A logged-in user without the required role gets `403` with a readable error page. They are not sent back to the login page. | P0 |
| FR-Z3 | The sample backend validates the forwarded access token's signature, issuer, audience and expiry against Auth0's JWKS, as defense in depth. | P0 |
| FR-Z4 | The backend can read the user's roles from the validated token, to show that fine-grained checks can live in the app. | P1 |
| FR-Z5 | A machine-to-machine route accepts an Auth0 client-credentials bearer token directly (no browser session). | P2 |

### 7.4 Session lifecycle

| ID | Requirement | Priority |
|----|-------------|----------|
| FR-S1 | **Login** creates an encrypted, `Secure`, `HttpOnly`, `SameSite=Lax` session cookie. | P0 |
| FR-S2 | **Logout** clears the oauth2-proxy session **and** ends the Auth0 session (redirect to Auth0's logout endpoint), then returns to a signed-out page. The next request to a protected route asks for credentials again. | P0 |
| FR-S3 | **Session expiry:** once the cookie lifetime (`--cookie-expire`) passes, the user is sent back to log in. For the demo, set short values (for example a few minutes). | P0 |
| FR-S4 | **Token refresh:** before the access token expires, oauth2-proxy uses the refresh token (`--cookie-refresh`) to get a new one. The user is not interrupted and the backend receives a valid token. | P1 |
| FR-S5 | Cookie lifetimes are set in `.env` and the access-token lifetime on the Auth0 API, so both can be shortened for testing. | P1 |

### 7.5 Local stack and developer experience

| ID | Requirement | Priority |
|----|-------------|----------|
| FR-D1 | `docker-compose.yml` defines three services: `nginx`, `oauth2-proxy` and `backend`. | P0 |
| FR-D2 | The sample backend is a small echo-style API in **Node.js (current LTS) with Express**, returning the identity headers and token claims it received. JWT validation (FR-Z3) uses Auth0's `express-oauth2-jwt-bearer` middleware. See decision D2 in §13.1. | P0 |
| FR-D3 | Secrets (client ID, client secret, cookie secret) come from `.env`. A committed `.env.example` documents every variable. `.env` is git-ignored. | P0 |
| FR-D4 | Only NGINX publishes a host port. The backend is not reachable from the host. | P0 |
| FR-D5 | The README covers prerequisites, Auth0 setup, certificate generation, `.env` setup and `docker compose up`. A new developer reaches a working login in under 30 minutes. | P0 |

## 8. Non-functional requirements

| ID | Requirement |
|----|-------------|
| NFR-1 | **Security:** no secrets committed. Cookies are encrypted and signed. HTTPS everywhere, including locally. |
| NFR-2 | **Performance:** measure the latency `auth_request` adds per request (p50 and p95, with a warm session) and report it. No target; this is a finding. |
| NFR-3 | **Observability:** NGINX access logs include the authenticated user and the auth subrequest status. oauth2-proxy logs are visible through `docker compose logs`. |
| NFR-4 | **Portability:** runs on Windows (Docker Desktop), macOS and Linux. |
| NFR-5 | **Maintainability:** each setting in `nginx.conf` and the oauth2-proxy config has a short comment explaining it. |

## 9. Test plan and acceptance

Each scenario is run by hand using the demo script, and is automated where practical (for example curl or Playwright).

| # | Scenario | Expected result | Covers |
|---|----------|-----------------|--------|
| T1 | Request `/health` without a session | `200` | FR-G4 |
| T2 | Request a protected route without a session | `302` to `/oauth2/start`, then to Auth0 | G1, FR-G3 |
| T3 | Log in as either test user | Returned to the original URL; backend echoes user, email and token | G1, G2 |
| T4 | Non-admin user requests `/admin/` | `403` | G3, FR-Z2 |
| T5 | Admin user requests `/admin/` | `200` | G3, FR-Z1 |
| T6 | Log out, then request a protected route | Credentials asked for again at Auth0 (no silent login) | G4, FR-S2 |
| T7 | Wait past cookie expiry, then request a protected route | Redirected to login | G4, FR-S3 |
| T8 | Wait past access-token expiry but within cookie lifetime | Request succeeds; backend sees a new, valid token | G4, FR-S4 |
| T9 | Send a request with a tampered session cookie | Treated as unauthenticated (redirect or `401`) | NFR-1 |
| T10 | Send spoofed `X-Auth-Request-User` from the client | Header replaced by the gateway; spoofed value never reaches the backend | FR-G6 |
| T11 | Call the backend with an expired or invalid JWT (bypassing oauth2-proxy) | Backend returns `401` | FR-Z3 |
| T12 | Call the backend directly from the host, skipping NGINX | Connection refused / not reachable | FR-D4 |
| T13 | Fresh clone, fill `.env`, `docker compose up` | Stack healthy and T1–T3 pass | G5 |

**Done:** all P0 requirements met and T1–T7 and T9–T13 pass. T8 must pass if FR-S4 is delivered.

## 10. Milestones

| Phase | Work | Estimate | Exit criteria |
|-------|------|----------|---------------|
| 1. Auth0 setup | Tenant, application, API, role, test users, roles Action | 0.5 day | FR-A1–A5 done and documented |
| 2. Local stack | Compose file, mkcert certificates, `.env.example`, Node.js/Express sample backend | 1 day | All containers start; `/health` returns `200` |
| 3. Gateway wiring | `auth_request`, `/oauth2/` proxying, identity headers, header stripping | 1 day | T1–T3, T10 pass |
| 4. Authorization and API protection | Role gating, backend JWKS validation, optional M2M route | 1–2 days | T4, T5, T11 pass |
| 5. Testing | Session lifecycle, negative and security tests | 1 day | Full test matrix run; results recorded |
| 6. Write-up | README, architecture diagram, demo script, findings | 0.5 day | Deliverables in §11 complete |
| | **Total** | **5–7 days** | |

## 11. Deliverables

- `docker-compose.yml`, `nginx/nginx.conf`, oauth2-proxy config, sample backend source
- `.env.example`
- `README.md` with setup steps and the goal statement
- Architecture diagram (from §6.2, refined)
- Demo script: a step-by-step walkthrough of T1–T8
- Findings document (§12)

## 12. Findings to report

The write-up must cover:

- **Latency** added by `auth_request` (NFR-2).
- **Gaps** in the pattern, for example: logout behavior across multiple apps, handling of API vs browser clients, how large the session cookie gets with tokens in it.
- **Production needs:**
  - High availability for NGINX and oauth2-proxy
  - A shared session store (Redis) so sessions survive restarts and work across replicas
  - Secrets management and rotation of client and cookie secrets
  - Rate limiting on `/oauth2/` and protected routes
  - Real TLS certificates and rotation
  - Monitoring and alerting on auth failures
- **Recommendation:** adopt, adopt with changes, or reject the gateway pattern, and whether NGINX Plus's native OIDC module would be worth the cost.

## 13. Risks and open questions

| Risk / question | Impact | Mitigation |
|-----------------|--------|------------|
| Auth0 roles are not in tokens by default | Role gating fails | FR-A5: post-login Action adds a namespaced roles claim |
| Large session cookies (tokens stored in the cookie) exceed header or cookie size limits | Requests fail | Watch cookie size; note Redis session store as the production fix; increase NGINX header buffers if needed |
| Refresh tokens need `offline_access` and API configuration | FR-S4 fails silently | FR-A6; test T8 explicitly |
| Containers don't trust the mkcert root CA, and `localhost` inside a container points to that container | TLS or connection errors between services | Services talk over the internal Docker network by service name; only the browser uses `https://localhost` |
| Free Auth0 tier limits | Low for a prototype | None needed |

### 13.1 Decisions

| ID | Decision | Rationale |
|----|----------|-----------|
| D1 | **Auth0 tenant:** the project owner creates and owns a free Auth0 developer tenant. No shared tenant is needed. | Free and enough for a prototype. Others reproduce the setup in their own tenant using the documented steps (FR-A7). |
| D2 | **Sample backend:** Node.js (current LTS) with Express and `express-oauth2-jwt-bearer`. | Fastest to build. Auth0's own middleware validates signature, issuer, audience and expiry against the JWKS from two settings (issuer URL and audience), so FR-Z3 is a few lines. Runs on the official `node` image with no build step, and Auth0's quickstarts and samples use this stack. Python (FastAPI with PyJWT) would also work but needs more manual JWKS and claim-checking code. |
