# Auth0 tenant setup (FR-A7)

Click-by-click steps to configure an Auth0 tenant for the NGINX + Auth0 gateway prototype. Follow the sections in order. Dashboard labels match the Auth0 dashboard as of December 2026; they may move in later versions.

Never record passwords, client secrets, tokens or recovery codes in this repository.

Placeholders used below:

| Placeholder | Meaning |
| --- | --- |
| `<tenant>` | Your Auth0 tenant name, e.g. `dev-my-gateway` |
| `<tenant>.us.auth0.com` | Your tenant domain (the region part may differ) |
| `<username>+alice@gmail.com`, `<username>+bob@gmail.com` | Mailbox aliases you can receive mail at |

## Fixed names

| Item | Value |
| --- | --- |
| API identifier (audience) | `https://api.gateway.local` |
| Roles claim | `https://gateway.example/roles` |
| Role | `admin` |
| Test user with the admin role | `alice` |
| Test user with no role | `bob` |
| Application name | `nginx-gateway` |
| Machine-to-machine application | `gateway-m2m` |

The audience and roles claim are distinct identifiers. The gateway, the Action and the backend expect these exact strings.

## Checklist

- [ ] Developer tenant created (section 1).
- [ ] Regular Web Application `nginx-gateway` created and configured (FR-A1, FR-A2).
- [ ] Domain, Client ID and Client Secret stored in the git-ignored `.env`.
- [ ] `Gateway API` created with audience `https://api.gateway.local`, RS256, a 300-second access token lifetime and Offline Access (FR-A3, FR-A6).
- [ ] Tenant Default Audience set to `https://api.gateway.local`.
- [ ] `nginx-gateway` authorized for user access on `Gateway API` (section 3.4).
- [ ] Role `admin` created.
- [ ] Users `alice` and `bob` created, `admin` assigned to `alice` only, both emails verified (FR-A4).
- [ ] `add-roles-claim` Action deployed and attached to the Post Login flow (FR-A5).
- [ ] Optional: `gateway-m2m` created and authorized for `Gateway API` (FR-Z5, P2).
- [ ] Phase 1 checks in section 7 pass.

## 1. Tenant

1. Open <https://manage.auth0.com/> and sign up or sign in.
2. Create a free developer tenant:

   | Setting | Value |
   | --- | --- |
   | Tenant name | `<tenant>` |
   | Region | United States (`us`) or your nearest region |
   | Environment | Development |

3. Check the tenant name and region in the dashboard tenant selector before changing settings.
4. Use the domain Auth0 actually assigns (`<tenant>.us.auth0.com` for the US region).

No billing details or paid add-ons are needed. The dashboard may show a trial banner; no trial-only feature is used.

## 2. Application (FR-A1, FR-A2)

### 2.1 Create the application

1. Open **Applications → Applications**.
2. Check for an existing `nginx-gateway` application before creating another.
3. Click **Create Application** and select **Create Manually**.
4. Enter the name `nginx-gateway`.
5. Select **Regular Web Application**.
6. Leave the third-party ownership option off; this is a first-party application.
7. Click **Create**. Auth0 generates a Client ID and Client Secret.
8. Check that the application detail page shows `nginx-gateway` and **Regular Web Application**.

### 2.2 Configure callback and logout URLs

These fields are on the application's **URLs** tab. The **Settings → Application URIs** section links to that tab.

1. Open `nginx-gateway` → **URLs**.
2. Set **Allowed Callback URLs** to `https://localhost/oauth2/callback`. Press **Tab** to commit it as a URL item.
3. Set **Allowed Logout URLs** to `https://localhost/signed-out`. Press **Tab** to commit it.
4. Leave **Allowed Web Origins** and **Allowed Origins (CORS)** empty.
5. Click **Save** in the unsaved-changes bar and wait for **Successfully saved your changes**. Changes can take up to 30 seconds to apply.

The dashboard may suggest turning off the confirmation prompt for non-verifiable callback URIs such as localhost. This setup leaves that tenant setting unchanged.

### 2.3 Configure client authentication

1. Open the application's **Credentials** tab.
2. Under **Client Authentication Methods**, select **Client Secret (Basic)**. The default is **Client Secret (Post)**.
3. Click **Save** in that section and check that **Client Secret (Basic)** stays selected.

Do not select **None**, create an additional credential, or rotate the client secret.

### 2.4 Verify grant types

1. Open the application's **Settings** tab and expand **Advanced Settings** at the bottom.
2. Select **Grant Types**.
3. Check that **Authorization Code** and **Refresh Token** are enabled. Enable them and save if not.

**Implicit** and **Client Credentials** are enabled by default. The gateway does not need them, and leaving them on does not affect it.

### 2.5 Store local credentials

1. Open the application's **Settings → Basic Information**.
2. Copy **Domain** and **Client ID**, and use the **Copy** button for **Client Secret**. The secret can stay masked in the dashboard.
3. Put the values in the project's root `.env` (start from `.env.example`):

   ```dotenv
   AUTH0_DOMAIN=<tenant>.us.auth0.com
   AUTH0_CLIENT_ID=<the application's client ID>
   AUTH0_CLIENT_SECRET=<the application's client secret>
   ```

4. Keep `.env` untracked: `.gitignore` excludes it, and `git status` must not list it.
5. Never put the secret in documents, source code, screenshots or commit messages.

## 3. API / audience (FR-A3, FR-A6)

### 3.1 Create Gateway API

1. Open **Applications → APIs**.
2. Click **Create API**. The dashboard opens **Create Custom API**.
3. Set **Name** to `Gateway API`.
4. Set **Identifier** to `https://api.gateway.local`. This identifier cannot be changed later.
5. Leave **JSON Web Token (JWT) Profile** set to **Auth0**.
6. Set **JSON Web Token (JWT) Signing Algorithm** to **RS256**.
7. Leave both access-policy defaults at **Per-app authorization** (**Within user-delegated access** and **Within client access**).
8. Click **Create**, then check that the detail page shows **Gateway API**, **Custom API** and identifier `https://api.gateway.local`.

Applications and the backend refer to the API by its audience string, not by its internal ID.

### 3.2 Configure token lifetime and Offline Access

1. Open **Gateway API → Settings**.
2. Under **Access Token Expiration**, change **Maximum Access Token Lifetime** from `86400` to `300` seconds.
3. Change **Implicit / Hybrid Flow Access Token Lifetime** from `7200` to `300` seconds. It cannot exceed the maximum lifetime, so lowering both keeps the settings consistent. This does not enable any extra grant type.
4. Under **Access Token Settings**, check the JWT profile is **Auth0** and the algorithm **RS256**.
5. Under **RBAC Settings**, leave **Enable RBAC** and **Add Permissions in the Access Token** off. The roles claim comes from the Action in section 5.
6. Under **Access Settings**, turn **Allow Offline Access** on so applications can get refresh tokens for this API.
7. Click **Save** and check that both lifetime fields read `300` and **Allow Offline Access** is on.

The 300-second lifetime is deliberately short so token refresh (T8) and expiry (T11) can be watched.

### 3.3 Configure the tenant Default Audience

1. Open **Settings** in the tenant's main navigation, then the **General** tab.
2. Find **API Authorization Settings → Default Audience**.
3. Enter `https://api.gateway.local` and select **Gateway API — https://api.gateway.local** from the dropdown. Do not select the Auth0 Management API.
4. Leave **Default Directory** unchanged.
5. Click **Save** and check that the value persists after a page reload.

### 3.4 Notes and application access

- **Tenant-wide effect:** Default Audience is equivalent to adding the audience to every authorization request for every application in the tenant. Use a dedicated development tenant.
- **Why a default audience:** oauth2-proxy then receives an RS256 JWT access token for `https://api.gateway.local` that the backend can validate, instead of a token intended only for Auth0's userinfo endpoint.
- **Authorize the application for user access (required):** with **Per-app authorization**, `nginx-gateway` must be granted access in **Applications → APIs → Gateway API → Application Access**. Without the grant, `/authorize` returns `error=invalid_request` with `Client ... is not authorized to access resource server "https://api.gateway.local"`. Because the Default Audience applies to every login, no login can succeed until this grant exists.
- **Check:** an unauthenticated `/authorize` request for `nginx-gateway` should answer with a 302 to `/u/login`, not a redirect carrying `error=invalid_request`.

## 4. Role and users (FR-A4)

### 4.1 Create the admin role

1. Open **User Management → Roles**.
2. Check for an existing `admin` role before creating another.
3. Click **Create Role**.
4. Set **Name** to `admin` and **Description** to `Administrator role for the NGINX gateway development prototype.`
5. Click **Create** and check that the role detail page shows `admin`.

No API permissions are added to the role.

### 4.2 Create the test users

Connection: `Username-Password-Authentication`. Identities: `alice` with `admin`, and `bob` with no role. Both emails must be verified, because oauth2-proxy rejects unverified emails by default.

1. Open **User Management → Users**. Check for existing users first to avoid duplicates.
2. Open **Create User → Create via UI**.
3. Check that **Connection** is `Username-Password-Authentication`.
4. For Alice, enter `<username>+alice@gmail.com` and a password. **Create Another** keeps the form open for the second user.
5. For Bob, enter `<username>+bob@gmail.com` and a separate password, then click **Create**.
6. Check that both addresses appear in the user list with connection `Username-Password-Authentication`.

The creation form has no Username field. `alice` and `bob` are the prototype's logical identities, told apart by their email aliases; the dashboard Name fields hold the full email addresses.

### 4.3 Assign admin to Alice only

1. Open **User Management → Users → `<username>+alice@gmail.com`** → **Roles**.
2. Click **Assign Roles**, select `admin` and confirm.
3. Check that the role table lists `admin` with assignment **Direct**.
4. Open **User Management → Users → `<username>+bob@gmail.com` → Roles** and leave it empty. It should read **There are no roles assigned to this user yet**.

### 4.4 Verify both emails

1. Open the verification email Auth0 sends each user and follow its link. If an email needs resending, use the user's verification-email action in the dashboard.
2. The Auth0 result page should show **Email Verified**.
3. In the dashboard, open each user's **Details** tab and check that **Email** has the **VERIFIED** badge.

Alternatively, mark the emails verified with the Management API (`PATCH /api/v2/users/{id}` with `{"email_verified": true}`).

Expected state:

| User | Connection | Assigned roles | Email status |
| --- | --- | --- | --- |
| Alice (`<username>+alice@gmail.com`) | `Username-Password-Authentication` | `admin` (Direct) | Verified |
| Bob (`<username>+bob@gmail.com`) | `Username-Password-Authentication` | None | Verified |

## 5. Roles claim Action (FR-A5)

### 5.1 Create the Action

The source is [actions/add-roles.js](actions/add-roles.js). The claim key must be exactly `https://gateway.example/roles`.

1. Open **Actions → Library → Custom**.
2. Open **Create Action → Create Custom Action**.
3. Set **Name** to `add-roles-claim`.
4. Select **Trigger → Login / Post Login**.
5. Leave **Runtime** at **Node 22 (Recommended)**.
6. Click **Create**.
7. Replace the entire default template in the code editor with the source below, pasted as plain text so no template fragments remain.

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

The Action needs no secrets or extra dependencies.

### 5.2 Deploy the Action

1. Review the source, including both `setCustomClaim` calls.
2. Click **Deploy** and wait for it to finish.
3. Check that the editor shows **Action is up to date** and that **Deploy** and **Save Draft** are disabled.

Deploying alone does not run the Action at login; it must also be attached to the flow.

### 5.3 Attach to Post Login and apply

1. Open **Actions → Triggers**.
2. Under **Sign Up & Login**, open **post-login**. Dismiss the Actions introduction on first use.
3. In **Add Action → Custom**, find the `add-roles-claim` card.
4. Drag the card by the dots at its right edge into the connection between **Start (User Logged In)** and **Complete (Token Issued)**.
5. Check that an `add-roles-claim` node appears and **Apply** becomes enabled, then click **Apply**.
6. Reload the page and check that the flow is **Start → add-roles-claim → Complete** and the dashboard reports **All changes are live**. The live message alone is not enough if the flow still holds only Start and Complete.

After a fresh login, the claim should be `["admin"]` for Alice and `[]` for Bob in both the ID token and the access token.

## 6. Machine-to-machine client (FR-Z5, P2, optional)

`gateway-m2m` is a **Machine-to-Machine Application** authorized for **Gateway API** (`https://api.gateway.local`). It is used only for the optional bearer-token API test.

1. Open **Applications → Applications** and check that no `gateway-m2m` exists yet. Auth0 may already list a **Gateway API (Test Application)**; leave it unchanged.
2. Click **Create Application** and use **Create Manually**.
3. Set **Name** to `gateway-m2m`, select **Machine-to-Machine Application** and leave third-party ownership off.
4. Click **Create**. Auth0 generates a client secret.
5. Select **Gateway API** and complete its authorization.
6. Open the application's **API Access** tab. In the **Gateway API** row, the **Client Access** column should show a green check. The API defines no permissions, so it shows **0 / 0 permissions granted**; the green check is what confirms the authorization.

Keep this client's secret out of the repository. The Post Login Action does not run for client-credentials tokens, so they carry no roles claim.

## 7. Verify Phase 1

### 7.1 Roles claim Action test (simulated event)

1. Open **Actions → Library → add-roles-claim** and check it shows **Action is up to date**.
2. Click the **Test** play icon in the editor's left toolbar.
3. Replace the test **Event** JSON with [actions/test-event.example.json](actions/test-event.example.json). Fill in your Alice user ID, email, tenant and client ID if you like; the Action only reads `authorization.roles`. Keep a filled-in copy as `actions/test-event-alice.json`, which is git-ignored.
4. Click **Run** and inspect **Test Results → Commands** and **Error**.

Expected commands:

```json
[
  {
    "name": "https://gateway.example/roles",
    "target": "idToken",
    "type": "SetCustomClaim",
    "value": ["admin"]
  },
  {
    "name": "https://gateway.example/roles",
    "target": "accessToken",
    "type": "SetCustomClaim",
    "value": ["admin"]
  }
]
```

Expected **Error**: `{}`. Running the test does not change the deployed Action.

The test harness needs a full event. A reduced event with only `authorization` and `user` fails with `Cannot read properties of undefined (reading 'id')`; the example file includes the transaction, tenant, client and connection context that avoids this.

This test only shows that the Action turns a supplied role list into the right claims. Real tokens are checked in the end-to-end tests (T3–T5, T11).

### 7.2 OpenID discovery issuer

Fetch the discovery document and check the issuer, including its trailing slash. From PowerShell:

```powershell
curl.exe --fail --silent --show-error "https://<tenant>.us.auth0.com/.well-known/openid-configuration" |
  ConvertFrom-Json |
  Select-Object -ExpandProperty issuer
```

From Git Bash, Linux or macOS:

```sh
curl -fsS "https://<tenant>.us.auth0.com/.well-known/openid-configuration" | grep -o '"issuer":"[^"]*"'
```

Expected issuer: `https://<tenant>.us.auth0.com/`. It must match exactly, including the trailing `/`, because oauth2-proxy and the backend compare it with the token's `iss` claim.
