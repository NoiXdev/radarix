# Sign-in diagnostics: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Log why an account needs a new sign-in, and let "Add account…" count as a new sign-in for an account that waits for one.

**Spec:** `docs/specs/2026-12-01-radarix-sign-in-diagnostics-design.md`

## Global Constraints

- **Never log a token,** an `Authorization` header or a credential value.
- **Swift and builds:**
  - Swift 6 strict concurrency, macOS 15, no new warnings;
  - the build must pass on Xcode 26.6 / Swift 6.3.
- **Strings:** no new UI strings.
- **Commits:**
  - Conventional Commits;
  - footer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`;
  - commit on branch `fix/sign-in-diagnostics`, never push.

## Review Focus

1. Re-signing in through "Add account…" on a healthy account that is already in the list → still shows "already added" (`renewsSignIn == false`).
2. "Sign in again" (`isSigningInAgain`) → unchanged.
3. A 401 that is not confirmed → logged at notice, not at error.

### Task 1: Logs and `renewsSignIn`

**Files:**
- `Packages/RadarixKit/Sources/RadarixKit/GitHub/GitHubClient.swift`
- `Packages/RadarixKit/Sources/RadarixKit/Controller/AccountSession.swift`
- `Packages/RadarixKit/Sources/RadarixKit/Controller/RadarixController.swift`
- `Packages/RadarixKit/Sources/RadarixKit/Controller/AddedAccount.swift`
- `App/Settings/AccountSettings.swift`
- Test: `Packages/RadarixKit/Tests/RadarixKitTests/RadarixControllerTests.swift`

- [ ] **Step 1: Write the failing tests:**
  - `addAccountRenewsAccountThatNeedsSignIn`:
    - seed, `scriptRepositories("o", .failure(.unauthorized))`, `setViewer(.failure(.unauthorized))`, `restoreSessions()`;
    - then `setViewer(.success(Viewer(id: me, login: "me")))`;
    - `let added = try await controller.addAccount(token: "pat-new", kind: .personalToken)`;
    - expect `added.isNew == false`, `added.renewsSignIn == true`.
  - `addAccountOnHealthyAccountDoesNotRenew`:
    - seed, `restoreSessions()`, then `addAccount`;
    - expect `added.renewsSignIn == false`.
- [ ] **Step 2:** Run `cd Packages/RadarixKit && swift test --filter RadarixControllerTests`. It must FAIL to compile.
- [ ] **Step 3: Implement.**
  - Add `renewsSignIn` to `AddedAccount`, with an init default of false.
  - Set it in `addAccount` from `previous?.auth == .needsReauth`.
  - Change `AddAccountSheet.handle` as the spec says.
  - Add the log lines from spec goal 1:
    - `GitHubClient` gets its own `Logger(subsystem: "dev.noix.radarix", category: "github")`;
    - the 401 path is logged in `perform` before it throws;
    - in `AccountSession`, log at the places that set `auth = .needsReauth` after confirmation, and in the unconfirmed branch;
    - in the controller, log the credential load errors with `String(describing: error)`.
- [ ] **Step 4:** Run `swift test`. Everything must PASS. Then build the app:

  ```bash
  xcodegen generate
  xcodebuild -scheme Radarix -configuration Debug build
  ```

  The build must end in `BUILD SUCCEEDED` with no new warnings.
- [ ] **Step 5:** Commit `fix: log why an account needs a new sign-in and count Add account as one`.
