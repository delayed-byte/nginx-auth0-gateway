# Demo script (about 10 minutes)

Shows goals G1–G4 end to end. Audience: engineers deciding whether to centralize authentication at the gateway.

## Before you start

- Stack running: `docker compose up --build`, all three containers up (`docker compose ps`).
- Browser restarted after `gen-certs.sh`, so `https://localhost` shows no certificate warning.
- Use a **fresh private window**. Have DevTools ready (F12) and two terminals: one in the repo (Git Bash), one running `docker compose logs -f nginx`.
- Credentials for `alice` (admin) and `bob` (no role) at hand. Do not show them on screen.

`tests/lib.sh` defines `gcurl` (curl with the mkcert CA and `--ssl-no-revoke`) and finds mkcert even when it is not on the Git Bash PATH, so the curl steps below use it.

## Walkthrough

| Min | Step | Say / show | Expected |
|-----|------|-----------|----------|
| 0:00 | **Intro** | One slide or the README diagram: browser → NGINX → oauth2-proxy → Auth0, backend behind NGINX with no login code. | |
| 1:00 | **Health check.** Open `https://localhost/health`. | Public route, no session. Certificate is trusted (mkcert). | `{"status":"ok"}` |
| 1:45 | **Backend not exposed.** Terminal: `curl http://localhost:3000/health` | Only NGINX publishes ports (T12). | Connection refused |
| 2:15 | **Login as bob.** Open `https://localhost/app/`. | Redirect to Auth0 (G1). Log in as bob. | Back on `/app/` with JSON |
| 3:15 | **Read the JSON.** | `headers.user` and `headers.email` come from NGINX. `token.aud` lists `https://api.gateway.local` (plus Auth0's `/userinfo`, because `openid` is requested), `roles` is `[]`, and `headers.groups` is `null`. The backend never called Auth0 for identity (G2). In DevTools → Application → Cookies, show `_oauth2_proxy` is `HttpOnly` and `Secure`; no token in JS-reachable storage. | |
| 4:15 | **Role gate: bob on `/admin/`.** | No `admin` role, so oauth2-proxy answers 403 and NGINX serves the friendly page (G3, T4). | 403 page |
| 4:45 | **API behaviour.** Open `https://localhost/api/` in a second fresh private window. | Same gateway, different failure mode: JSON 401, no redirect (FR-G7). | `{"error":"unauthorized"}` |
| 5:15 | **Logout.** Open `https://localhost/logout`. Then `/app/`. | Both the gateway cookie and the Auth0 session end (T6). Auth0 asks for the password; there is no silent login. | `/signed-out`, then login page |
| 6:00 | **Login as alice, `/admin/`.** | Roles claim added by the Auth0 Action. | 200; `token.roles` contains `admin`; `headers.groups` contains `admin` |
| 7:00 | **Backend's decoded token.** Point at `token.sub`, `aud`, `roles`, `issuedAt`, `expiresAt`. | The backend validated signature, issuer, audience and expiry itself (defense in depth). Lifetime is 5 minutes. | |
| 7:45 | **Access log.** Switch to the NGINX log terminal. | Each line has `user=<Auth0 id>`, `rt=` (total time) and `urt=` (upstream time) (NFR-3). | Alice's id on `/app/` and `/admin/`; `-` on public routes; empty on unauthenticated protected requests |
| 8:30 | **Tampered cookie.** Copy the `_oauth2_proxy` cookie value from DevTools, flip the last character, send it: <br>`curl -s -o /dev/null -w '%{http_code}\n' --cacert "$(mkcert -CAROOT)/rootCA.pem" -H "Cookie: _oauth2_proxy=<tampered>" https://localhost/app/` | The encrypted, signed cookie is rejected (T9). If your session is split (`_oauth2_proxy_0`, `_1`), tamper with the last character of the last part and send all parts. | `302` to login |
| 9:15 | **Spoofed identity header.** <br>`. tests/lib.sh; gcurl -H 'X-Auth-Request-User: attacker' https://localhost/public/` | Client-supplied identity never reaches the backend (T10). | Response has no `attacker` |
| 9:45 | **Wrap-up.** | Result against G1–G5, the gaps and production needs from [findings.md](findings.md), and the recommendation. | |

You can also run the automated version of the last three checks: `./tests/smoke.sh` (add `COOKIE_HEADER=...` for the logged-in checks; see the file header).

## Optional extras (if time allows)

- **Refresh (T8):** note `token.issuedAt`, reload `/app/` after about 3 minutes. `issuedAt` has changed because oauth2-proxy refreshed the token using the refresh token (FR-S4). This needs wall-clock time, so run it beforehand and show the result.
- **Expiry (T7):** idle longer than `COOKIE_EXPIRE` (10 min), reload, and the browser is redirected to Auth0.

## If something goes wrong

| Symptom | Quick fix |
|---------|-----------|
| Certificate warning | Restart the browser; `mkcert -install` |
| Login loops | Use `https://localhost`, not `http`; check cookies are stored |
| alice gets 403 | Log out and in again (roles are read at login); check the Action is in the post-login flow |
| Anything else | [implementation-plan.md §11](implementation-plan.md#11-troubleshooting) |
