import express from 'express';
import { auth } from 'express-oauth2-jwt-bearer';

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
// FR-Z4. Not claimIncludes(): in express-oauth2-jwt-bearer 1.x a failed claim check throws
// InvalidTokenError (401), but a valid token without the role must be 403 (findings 3.6).
const requireAdmin = (req, _res, next) => {
  const roles = req.auth?.payload?.[ROLES_CLAIM];
  if (Array.isArray(roles) && roles.includes('admin')) return next();
  next(Object.assign(new Error("Requires the 'admin' role"), { status: 403, code: 'insufficient_role' }));
};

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
  res.status(err.status ?? 500).json({ error: err.code ?? (err.status === 401 ? 'unauthorized' : 'server_error'), message: err.message });
});

app.listen(PORT, () => console.log(`backend listening on :${PORT}`));
