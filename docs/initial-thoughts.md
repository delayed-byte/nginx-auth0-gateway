# Initial thoughts

The starting brief for the prototype: its goal, the choice of integration path and a rough phased plan. The detailed requirements are in [PRD.md](PRD.md) and the build plan in [implementation-plan.md](implementation-plan.md).

## Goal

`nginx-auth0-gateway` shows that NGINX can serve as the single authentication gateway for backend apps, with Auth0 as the identity provider. Backends stay free of login code.

The prototype is a success when it proves five things:

1. **Login at the edge:** unauthenticated users who hit a protected route are sent to Auth0 to log in, using the OIDC Authorization Code flow, and are returned to the app.
2. **Identity forwarding:** NGINX passes verified user identity (user, email, access token) to backends in headers.
3. **Role-based access:** routes are allowed or denied based on Auth0 roles or claims. A user with the wrong role gets 403.
4. **Session lifecycle:** login, logout, session expiry and token refresh all behave correctly.
5. **Reproducibility:** the whole stack runs locally with one `docker compose up`.

**Out of scope:** production hardening, such as high availability, a shared session store, secrets management and rate limiting. These are written up as findings, not built.

**Why:** to decide whether to centralize authentication at the gateway instead of in each service.

## Step 0: Pick an integration path

The first decision is which NGINX edition to use, because that changes the build.

- **NGINX Plus (paid).** This has a built-in OIDC module that first shipped in NGINX Plus R34. Configuring an Auth0 provider takes only a few directives, and HTTP Basic client authentication is the module's default for Auth0. In later releases, R35 added RP-initiated logout and UserInfo support, and R36 added front-channel logout.
- **Open-source NGINX (free).** NGINX handles the routing and uses `auth_request` to hand authentication to oauth2-proxy, which talks to Auth0. A second free option is OpenResty with lua-resty-openidc.
- **Decision:** build the prototype on open source with oauth2-proxy. It costs nothing and works the same way as a production setup would. Move to the Plus module later if a subscription is bought.

## Phase 1: Set up Auth0 (about half a day)

- Create a free Auth0 tenant and a "Regular Web Application."
- Set the callback URL (for example, `https://localhost/oauth2/callback`) and the logout URL.
- Create an API (the "audience") if you want access tokens in JWT format for your backends.
- Add two test users and one role, so you can test authorization as well as login.

## Phase 2: Build the local stack (1 day)

- Use Docker Compose with three services: nginx, oauth2-proxy and a sample backend (such as an echo server or a small Node or Flask API).
- Use a self-signed TLS certificate (mkcert works well), because secure cookies need HTTPS.
- Keep secrets in a `.env` file: client ID, client secret and a cookie secret.

## Phase 3: Wire up NGINX (1 day)

- `location /oauth2/` proxies to oauth2-proxy.
- Protected locations use `auth_request /oauth2/auth;`, and a 401 response redirects to `/oauth2/start`.
- Forward user identity to the backend with `auth_request_set`, using the `X-Auth-Request-User`, `-Email` and `-Access-Token` headers.
- Leave a public route such as `/health` without authentication, so you can confirm that only the protected routes are gated.

## Phase 4: Add authorization and API protection (1–2 days)

- Gate routes by Auth0 role or group claims, using oauth2-proxy's `--allowed-group` or a custom claim.
- Have the backend validate the forwarded access token against Auth0's JWKS. This is defense in depth: the backend doesn't rely on NGINX alone.
- Optionally, add an API route that accepts a bearer token directly, for machine-to-machine clients.

## Phase 5: Test (1 day)

- Login, logout, session expiry and token refresh.
- An unauthenticated request should redirect; an authenticated user with the wrong role should get 403.
- Tampered cookies, an expired JWT and a direct request to the backend that skips NGINX should all fail.

## Phase 6: Write up (half a day)

- A README, an architecture diagram and a short demo script.
- Findings on latency, gaps and what production would need: high availability, a Redis session store, secrets management and rate limiting.

**Total: about 5–7 working days.** Success means a user logs in through Auth0, reaches a protected app through NGINX, gets the right access based on their role, and logs out cleanly.
