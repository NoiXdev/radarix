# Radarix: sign-in diagnostics and re-sign-in through "Add account". Design (short)

Status: the owner approved both parts ("Yes, build both"), 2026-12-01.

## Intent

Radarix 1.3.0 still loses its GitHub sign-in after a while. The evidence
points to GitHub revoking the token. Radarix was running without a break
from 2026-11-30 10:32, and 1.3.0 shows needs-reauth only after `/user` also
answers 401. There was no keychain read error in seven days of logs. The
likely trigger is GitHub's limit of ten OAuth tokens per user, app and
scope, but it is not proven. Two things are wanted:

1. **Evidence next time.** Radarix writes to the system log why and when an
   account needs a new sign-in.
2. **No misleading message.** Signing in through "Add account…" on an
   account that waits for a new sign-in works, but the sheet says the
   account "is already added". It must count as the new sign-in and close.

## Goals

1. **Logging** (`os.Logger`, subsystem `dev.noix.radarix`). The token is
   never logged.
   - **GitHub rejects a request (401) in `GitHubClient.perform`:**
     - level `.error`;
     - logs the method, the URL path and the `X-GitHub-Request-Id` header;
     - these values are `.public`.
   - **`AccountSession` confirms a 401 (needs-reauth set):**
     - level `.error`;
     - logs the account id and which step: the owners call, a repo list, a
       sync of items, or a repo refresh.
   - **`AccountSession` does not confirm a 401:**
     - level `.notice`;
     - logs the account id.
   - **`restoreSessions` finds no credential for an account in the list:**
     - level `.error`;
     - logs the account id.
   - **Credential load errors** log the `KeychainError` status number, not
     the generic localized description. This covers both places in the
     controller that log them.
   - **`addAccount` saves a credential:**
     - level `.notice`;
     - logs the account id, the credential kind, and whether the account
       was new, renewed or already signed in.
   - **`removeAccount` and `resetAllData`:**
     - level `.notice`;
     - log that a credential was deleted.
2. **Re-sign-in through "Add account".**
   - **Kit side:** `AddedAccount` gains `renewsSignIn: Bool`. It defaults
     to false in the init. `addAccount` sets it to true when the account
     was already in the list and its session had `auth == .needsReauth`.
   - **App side:** `AddAccountSheet.handle` closes the sheet when
     `added.isNew || added.renewsSignIn || isSigningInAgain`.

## Non-goals

- Switching to a GitHub App with refresh tokens.
- Revoking old tokens.
- New UI strings.

## Approaches

- **Our choice:** logging plus a flag on `AddedAccount`. It is small and
  gives evidence.
- **Rejected:** having the sheet read the session state before and after.
  The sheet would then depend on session identity again, and the 1.3.0 fix
  just removed that.
