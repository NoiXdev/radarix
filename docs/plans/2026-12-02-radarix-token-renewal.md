# Token renewal: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Radarix renews its expiring GitHub token by itself.

**Architecture:** `DeviceFlow` returns the full token answer and can refresh it. A `@MainActor` `TokenRenewer` per account owns the credential, renews it and saves it. `GitHubClient` asks a `TokenSource` for the token before each request and once more after a 401.

**Tech Stack:** Swift 6 strict concurrency, `RadarixKit`, Swift Testing, XcodeGen.

**Spec:** `docs/specs/2026-12-02-radarix-token-renewal-design.md`

## Global Constraints

- **Secrets:** never log or put into an error an access token, a refresh token or a response body of the token endpoint.
- **Host:** the refresh token goes only to `https://github.com/login/oauth/access_token`.
- **Renewal margin:** 5 minutes (300 s).
- **Keychain:** service, account key and accessibility attribute stay as they are.
- **No new UI strings, no UI changes.**
- **Builds:** macOS 15, no new warnings; must pass on Xcode 26.6 / Swift 6.3.
- **Commits:** Conventional Commits, footer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`, on branch `feat/token-renewal`, never push.

## Review Focus

1. The sync is cancelled while a renewal runs: the new credential is still saved.
2. The account is removed, reset or signed in again while a renewal runs: nothing is written to the keychain afterwards.
3. Several requests hit the expiry at once: exactly one refresh request.
4. Offline at expiry (wake from sleep): no "sign in again"; the next pass renews.
5. A second copy of Radarix renewed first: its credential is taken from the keychain.

### Task 1: Keep and refresh the token answer

**Files:**
- Modify: `Packages/RadarixKit/Sources/RadarixKit/Auth/CredentialStore.swift`, `Packages/RadarixKit/Sources/RadarixKit/Auth/DeviceFlow.swift`, `Packages/RadarixKit/Sources/RadarixKit/Controller/RadarixController.swift` (`completeDeviceFlow`, only so it compiles)
- Test: `KeychainCredentialStoreTests.swift`, `DeviceFlowTests.swift`

**Interfaces (produces):**
- `Credential.init(token:kind:refreshToken:expiresAt:refreshTokenExpiresAt:)`, the last three optional with default nil.
- `public struct OAuthToken: Sendable, Equatable { accessToken: String; refreshToken: String?; expiresAt: Date?; refreshTokenExpiresAt: Date? }` and `var credential: Credential` (kind `.oauth`).
- `DeviceFlow.waitForToken(_:) async throws -> OAuthToken`
- `DeviceFlow.refresh(_ refreshToken: String) async throws -> OAuthToken`
- `DeviceFlowError.refreshRejected(String)`: GitHub's error code. Thrown when the answer has an `error` field. Any other non-token answer throws `.http(status)`; transport errors pass through.

- [ ] **Step 1: Write the failing tests.**
  - `credentialFrom131StillLoads`: decode `{"token":"gho_x","kind":"oauth"}`; the three new fields are nil.
  - `keychainRoundTrip` also round-trips a credential with all fields, and a second `save` replaces the first.
  - `tokenAnswerKeepsRefreshToken`: an answer with `expires_in` 28800 and `refresh_token_expires_in` 15897600 gives both dates from `now()`.
  - `tokenAnswerWithoutExpiry`: the three optional values are nil.
  - `refreshSendsOnlyTheDocumentedFields`: the body has exactly `client_id`, `grant_type=refresh_token`, `refresh_token`; the URL is the token URL.
  - `rejectedRefreshCarriesTheCode`: `{"error":"bad_refresh_token"}` with status 200 and with status 400 throws `.refreshRejected("bad_refresh_token")`.
  - `serverErrorOnRefreshIsNotARejection`: status 502 throws `.http(502)`.
- [ ] **Step 2:** Run `swift test`; the new tests must FAIL.
- [ ] **Step 3: Implement.** `KeychainCredentialStore.save`: `SecItemUpdate` with the new value data; on `errSecItemNotFound` add; on any other failure delete and add as today.
- [ ] **Step 4:** Run `swift test`; everything must PASS.
- [ ] **Step 5:** Commit `feat: keep GitHub's refresh token and expiry`.

### Task 2: Renew the token

**Files:**
- Create: `Packages/RadarixKit/Sources/RadarixKit/Auth/TokenSource.swift`, `Packages/RadarixKit/Sources/RadarixKit/Auth/TokenRenewer.swift`
- Modify: `GitHub/GitHubClient.swift`, `Controller/RadarixController.swift`, `App/AppModel.swift`
- Test: create `TokenRenewerTests.swift`; extend `GitHubClientTransportTests.swift` and `RadarixControllerTests.swift`

**Interfaces (produces):**
- `public protocol TokenSource: Sendable { func token() async throws -> String; func renew(rejected: String) async throws -> String? }`. `renew` returns nil when there is nothing to renew with.
- `public struct StaticTokenSource: TokenSource` for personal tokens; `GitHubClient.init(token:...)` stays and wraps it; new `GitHubClient.init(tokens: any TokenSource, ...)`.
- `@MainActor public final class TokenRenewer: TokenSource` with `init(account:credential:store:refresh:now:)`, where `refresh` is `@Sendable (String) async throws -> OAuthToken`, and `func invalidate()`.
- `RadarixController.init`: `makeAPI` becomes `@Sendable (Credential, any TokenSource) -> GitHubAPI`; new parameter `oauthTransport: HTTPTransport = URLSessionTransport()` for every `DeviceFlow` it makes.
- `RadarixController.addAccount(credential:)`; `addAccount(token:kind:)` forwards to it.

**Behavior:**
- **`token()`:** retries a failed save first. Without a refresh token, or with more than 300 s left, returns the current token. Otherwise renews. A transient failure returns the current token while it has not expired, else throws.
- **`renew(rejected:)`:** if the current token is not `rejected`, returns the current one. Otherwise renews if there is a refresh token.
- **A renewal** runs in its own unstructured task that all callers await; it is never cancelled. It first loads the keychain: a stored token that differs from the current one is adopted. If that one is itself due, it is renewed. A keychain read error is ignored. Then it refreshes, takes the new credential, and saves it.
- **`refreshRejected`:** load the keychain again and adopt a different credential; otherwise remember the refresh token as dead and throw `GitHubError.unauthorized`. While dead, an expired token throws `.unauthorized` without any request.
- **Transient errors:** `URLError` becomes `.network`, `DeviceFlowError.http(s)` becomes `.http(s)`. Never `.unauthorized`.
- **`invalidate()`:** no save and no adoption afterwards. The check and the save run without a suspension point between them.
- **`GitHubClient.perform`:** gets the token, sends; on 401 calls `renew(rejected:)`; with a different token sends exactly once more; otherwise handles the 401 as today. The existing 401 log line stays.
- **Controller:** one renewer per OAuth session. It is invalidated in `addAccount` before the new credential is saved, in `removeAccount` before the delete, and in `resetAllData` before the wipe. The `viewer()` call in `addAccount` uses a `StaticTokenSource`. If the keychain call then throws in one of these, the old session must still be able to work: revalidate it or invalidate only after success, as long as no suspension point lies between.
- **Logs** as in spec goal 5, privacy `.public` for ids, dates and codes only.

- [ ] **Step 1: Write the failing tests.**
  - Renewer: `freshTokenIsNotRenewed`, `dueTokenIsRenewedAndSaved`, `concurrentCallersShareOneRenewal`, `cancelledCallerDoesNotLoseTheRenewal`, `invalidatedRenewerSavesNothing`, `failedSaveKeepsTheNewTokenAndRetries`, `anotherCopysCredentialIsAdopted`, `rejectedRefreshIsUnauthorized`, `offlineAtExpiryIsANetworkError`, `earlyRenewalFailureKeepsTheCurrentToken`, `staleRejectionReturnsTheCurrentToken`.
  - Client: `unauthorizedRenewsAndRetriesOnce`, `secondUnauthorizedIsNotRetried`, `staticTokenIsNotRetried`.
  - Controller: `removedAccountIsNotSavedByARunningRenewal`, `newSignInWinsOverARunningRenewal`, `offlineAtExpiryStaysSignedIn`, `rejectedRefreshNeedsReauth`.
- [ ] **Step 2:** Run `swift test`; the new tests must FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run `swift test`, then `xcodegen generate` and the Debug build. All green, no new warnings.
- [ ] **Step 5:** Commit `feat: renew the GitHub token before it expires`.
