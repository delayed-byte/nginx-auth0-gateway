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
