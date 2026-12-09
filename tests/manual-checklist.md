# Manual test checklist (plan 5.2)

Browser-driven tests that scripts cannot do. Use a **private window per test** so sessions do not leak
between them. Record result, date and notes in the tables as you go.

Settings under test (from `.env`): access token lifetime **5 min** (Auth0 API), `COOKIE_REFRESH=2m`,
`COOKIE_EXPIRE=10m`. If you change them, adjust the times below.

Test users: **bob** (no role), **alice** (`admin`).

## Where each PRD test is covered

| Test | How | Where |
|------|-----|-------|
| T1, T2, T12 | automated | `./tests/smoke.sh` |
| T9, T10 | automated (needs a cookie) | `COOKIE_HEADER=... ./tests/smoke.sh` |
| T3, T4, T5 | automated for status codes, plus the browser steps below | smoke.sh, rows below |
| T11 | automated | `WAIT_EXPIRY=1 ./tests/backend-token.sh` |
| T6, T7, T8, T13 | manual, timed | below |

## Getting the cookie for the scripts

DevTools → Application → Cookies → `https://localhost`. Copy **every** cookie whose name starts with
`_oauth2_proxy` (it may be split into `_oauth2_proxy_0`, `_oauth2_proxy_1`). Join them into one header value:

    COOKIE_HEADER='_oauth2_proxy_0=<a>; _oauth2_proxy_1=<b>'

A single unsplit cookie is just `COOKIE_HEADER='_oauth2_proxy=<v>'`. Do not paste cookies into chat logs or
commit them; they are bearer credentials until they expire.

## T3 / T4 / T5: login and roles

| Test | Steps | Expected | Result | Date | Notes |
|------|-------|----------|--------|------|-------|
| T3 | Open `https://localhost/app/`, log in as bob | Back at `/app/`; JSON shows bob's user, email, token (`roles: []`) | | | |
| T4 | As bob, open `/admin/` | 403 page | | | |
| T5 | Log out, log in as alice, open `/admin/` | 200, `roles` includes `admin` | | | |

## T6: logout ends the Auth0 session

| Steps | Expected | Result | Date | Notes |
|-------|----------|--------|------|-------|
| While logged in, open `/logout`, then open `/app/` | Lands on `/signed-out`; `/app/` asks for the **password** again (no silent login) | | | |

## T7: session expires when left idle

Cookie lifetime is 10 min. Do not touch the tab after logging in.

| Steps | Expected | Result | Date | Notes |
|-------|----------|--------|------|-------|
| 1. Private window, log in as bob, note the time (t0). 2. Leave it alone for **11 min**. 3. Reload `/app/`. | Redirected to Auth0 login. | | | |

Pass means the browser was sent to the login flow. Auth0 may sign you straight back in without a password if
its own session is still alive; that is not a failure (T6 covers the Auth0 session). To be sure the gateway
rejected the old cookie, look at the first request in DevTools → Network (tick *Preserve log*): it must be a
`302` to `/oauth2/start`.

## T8: access token is refreshed inside the cookie lifetime

Token lifetime is 5 min, refresh interval 2 min, cookie 10 min. `/app/` shows `token.issuedAt`.

| Time since login | Action | Expected | issuedAt seen | Result |
|------------------|--------|----------|---------------|--------|
| 0 | Log in as bob, open `/app/`, write down `token.issuedAt` | | | |
| ~3 min | Reload `/app/` | 200; `issuedAt` **changed** (refreshed) | | |
| ~6 min | Reload `/app/` | 200; token valid (the original token would be expired by now) | | |

Also check in DevTools that the `_oauth2_proxy*` cookie value changed after the ~3 min reload.
If `issuedAt` does not change but the page still loads, note it: it would mean the refresh is not happening
(or `Set-Cookie` is not reaching the browser, see plan section 11 "cookie split").

## Idle timeout or absolute limit? (answer for findings)

Run this as **one continuous session**, separate from T7. It continues straight on from T8 (same window,
same login): keep reloading `/app/` **every ~3 min** (never leave a gap near 10 min) and note the first
failure, if any.

| Minutes since login | 9 | 12 | 15 | 18 |
|---------------------|---|----|----|----|
| Result (200 / redirected) | | | | |
| `issuedAt` | | | | |
| Cookie *Expires* in DevTools | | | | |

- Still 200 after 10 min with the cookie *Expires* moving forward each refresh: `COOKIE_EXPIRE` is a
  **sliding/idle** limit (each refresh re-issues the cookie).
- Redirected to login at about 10 min despite steady activity: it is an **absolute** limit from login.
- Redirected earlier or at a different time: write down when; Auth0 refresh-token settings (inactivity or
  absolute lifetime in the application settings) may be the real limit, not oauth2-proxy.

Record the answer in `docs/findings.md`.

## T13: fresh clone

Goal: T1-T3 pass within 30 min of starting (FR-D5), following only the README.

| Step | Done | Notes |
|------|------|-------|
| `git clone` into a new empty folder (start the clock) | | |
| Copy `.env` from the working checkout (or fill `.env.example`) | | |
| `sh scripts/gen-certs.sh` | | |
| `docker compose up --build` (stop the original stack first: ports 80/443 clash) | | |
| T1 `/health` is 200; T2 `/app/` redirects; T3 login works in the browser | | |
| Clock stopped, total time | | |
| Anything the README left out | | |
