# Radarix: renew the GitHub sign-in. Design (short)

Status: the owner approved the approach ("Yes, build it"), 2026-12-02.

## Intent

Radarix keeps asking to sign in again after some hours. It should stay
signed in without the owner doing anything.

## Evidence

- On 2026-12-02 at 13:33:41, Radarix 1.3.1 started and read its credential
  (stored 2026-12-01 08:30). GitHub answered 401 to `GET /user` twice.
- GitHub's docs: an OAuth app can use expiring tokens. The access token then
  lasts 8 hours and comes with a refresh token. Radarix drops the refresh
  token and the expiry.
- **Not proven:** that the Radarix OAuth app has expiring tokens turned on.
  Goal 5 makes the next sign-in show it. Without expiring tokens this change
  does nothing.

## GitHub's rules (docs, "Authorizing OAuth apps")

- **Refresh request:** `POST https://github.com/login/oauth/access_token`
  with `client_id`, `grant_type=refresh_token` and `refresh_token`. No
  `client_secret` is needed for a token from the device flow.
- **Answer:** `access_token`, `expires_in`, `refresh_token`,
  `refresh_token_expires_in`, `scope`, `token_type`.
- **Rotation:** using a refresh token ends that refresh token and the old
  access token.
- **Error:** `bad_refresh_token` for an invalid or expired refresh token.

## Goals

1. **Keep what GitHub hands out.** `Credential` gains the optional fields
   `refreshToken`, `expiresAt` and `refreshTokenExpiresAt`. A credential
   stored by 1.3.1 still loads.
2. **Renew in time.** Before a request, a token with a refresh token that
   expires within 5 minutes is renewed.
3. **Renew after a 401.** A request that gets a 401 renews the token once
   and is sent once more. This covers a wrong clock.
4. **Never lose a rotated token.**
   - Only one renewal per account runs at a time; other callers wait for it.
   - Cancelling a caller never cancels a running renewal.
   - The new credential is saved before any request uses it. If the save
     fails, Radarix goes on with the new one in memory and tries the save
     again at the next token request.
   - Before it renews, Radarix reads the keychain. If another copy already
     renewed, it uses that credential. It does the same after a
     `bad_refresh_token`.
   - `KeychainCredentialStore.save` updates the item in place instead of
     deleting it first. It deletes and adds only when the update fails.
5. **Evidence.** Log, never with a token or refresh token:
   - at sign-in, whether the credential expires, when, and whether it can be
     renewed;
   - every renewal and its new expiry;
   - every failed renewal with GitHub's error code.
6. **Only a real rejection asks to sign in again.**
   - An OAuth error code in the answer ends the sign-in (`.unauthorized`).
   - Offline, 429, 5xx or an unreadable answer is a failed pass, never
     needs-reauth.
   - A token that has not expired yet is still used when an early renewal
     fails that way.

## Non-goals

- Requesting the `offline_access` scope or changing the scopes.
- Renewing personal access tokens.
- New UI or new strings.
- Renewing credentials stored by 1.3.1 or older. They have no refresh token,
  so the owner signs in once more.

## Anti-goals

The design has failed if:

- a renewal that finishes after the account was removed, reset or signed in
  again writes its credential to the keychain;
- a token or refresh token appears in a log, an error message or a file;
- the refresh token is sent to any host other than `github.com`.

## Approaches

1. **Our choice:** a token source per account that the API client asks
   before each request. Renewal, saving and waiting live in one place.
2. **Renew in the scheduler, every few hours.** Simpler, but it fails after
   the Mac slept past the expiry, and requests made outside a pass would
   still get a 401.
3. **Turn expiring tokens off in the OAuth app.** No code, but a stolen
   token would stay valid. The owner can still do this at any time.
