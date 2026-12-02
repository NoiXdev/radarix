import Foundation
import os

/// Owns the OAuth credential of one account: renews it before it expires and saves the new one.
///
/// Using a refresh token ends it and the old access token, so a new pair must never get lost, and
/// must never replace a newer sign-in or bring back a removed account. Everything here and in
/// `RadarixController` runs on the main actor and the keychain calls are synchronous: between the
/// check for `invalidate()` and the save, nothing else can run.
@MainActor
public final class TokenRenewer: TokenSource {
    /// A token with this much time left or less is renewed.
    private static let margin: TimeInterval = 300
    /// After a transient failure, no new refresh request for this long.
    private static let pause: TimeInterval = 30
    private static let log = Logger(subsystem: "dev.noix.radarix", category: "token")

    private let account: AccountID
    private let store: CredentialStore
    private let refresh: @Sendable (String) async throws -> OAuthToken
    private let now: @Sendable () -> Date

    private var credential: Credential
    /// The access token of the credential last known to be in the keychain. Any other one there
    /// comes from another copy of Radarix.
    private var storedToken: String
    /// Saving `credential` failed; the next token request tries again.
    private var needsSave = false
    /// GitHub rejected this refresh token. It is not sent again.
    private var deadRefreshToken: String?
    /// The last refresh failed for lack of network or a server problem.
    private var lastFailure: (error: GitHubError, date: Date)?
    private var isInvalidated = false
    private var renewal: Task<String, any Error>?

    /// `credential` is the one in `store`.
    public init(
        account: AccountID, credential: Credential, store: CredentialStore,
        refresh: @escaping @Sendable (String) async throws -> OAuthToken,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.account = account
        self.credential = credential
        self.store = store
        self.refresh = refresh
        self.now = now
        storedToken = credential.token
    }

    /// The account was removed or signed in again: from now on nothing is renewed, saved or
    /// adopted, not even by a renewal that is already running.
    public func invalidate() { isInvalidated = true }

    // MARK: TokenSource

    public func token() async throws -> String {
        // A running renewal saves its own result.
        if needsSave, renewal == nil, !adoptStored() { save() }
        guard !isInvalidated, credential.refreshToken != nil, isDue else { return credential.token }
        do {
            return try await renewedToken()
        } catch GitHubError.unauthorized {
            throw GitHubError.unauthorized
        } catch {
            // Only GitHub's rejection ends a sign-in; the current token is good until it expires.
            if let expiresAt = credential.expiresAt, expiresAt > now() { return credential.token }
            throw error
        }
    }

    public func renew(rejected: String) async throws -> String? {
        guard credential.token == rejected else { return credential.token }
        guard !isInvalidated, credential.refreshToken != nil else { return nil }
        return try await renewedToken()
    }

    // MARK: Renewal

    private var isDue: Bool {
        guard let expiresAt = credential.expiresAt else { return false }
        return expiresAt.timeIntervalSince(now()) <= Self.margin
    }

    /// Joins the running renewal or starts one. It has its own task, which nobody cancels: a
    /// cancelled caller must not cost the new pair.
    private func renewedToken() async throws -> String {
        if let renewal { return try await renewal.value }
        let task = Task {
            defer { renewal = nil }
            return try await runRenewal()
        }
        renewal = task
        return try await task.value
    }

    private func runRenewal() async throws -> String {
        while true {
            guard !isInvalidated else { return credential.token }
            if adoptStored(), !isDue { return credential.token }
            guard let refreshToken = credential.refreshToken else { return credential.token }
            guard refreshToken != deadRefreshToken else { throw GitHubError.unauthorized }
            if let lastFailure, (0..<Self.pause).contains(now().timeIntervalSince(lastFailure.date)) { throw lastFailure.error }
            // Keeps macOS from ending the app or napping it before the new pair is saved. It does not
            // delay a quit by the user.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .suddenTerminationDisabled, .automaticTerminationDisabled],
                reason: "Renewing the GitHub token")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let renewed: Credential
            do {
                renewed = try await refresh(refreshToken).credential
            } catch DeviceFlowError.refreshRejected(let code) {
                logFailure("GitHub's error code \(code)")
                deadRefreshToken = refreshToken
                // Another copy may have used the refresh token first: look into the keychain again.
                continue
            } catch DeviceFlowError.http(let status) {
                throw transientFailure(.http(status), "HTTP \(status)")
            } catch let error as URLError {
                throw transientFailure(.network(error.localizedDescription), "network error \(error.code.rawValue)")
            } catch {
                throw transientFailure(.network(error.localizedDescription), "other error")
            }
            lastFailure = nil
            // Another copy signed in while GitHub answered: its credential wins, this pair is dropped.
            if adoptStored() {
                if isDue { continue }
                return credential.token
            }
            credential = renewed
            let expiry = credential.expiresAt?.formatted(.iso8601) ?? "never"
            Self.log.notice("Renewed the token of account \(self.account.rawValue, privacy: .public), expires: \(expiry, privacy: .public)")
            save()
            return credential.token
        }
    }

    /// Logs a failure that says nothing about the sign-in and remembers it for `pause`.
    private func transientFailure(_ error: GitHubError, _ reason: String) -> GitHubError {
        logFailure(reason)
        lastFailure = (error, now())
        return error
    }

    // MARK: Keychain

    /// Takes over the credential another copy of Radarix stored. Returns whether there was one; a
    /// keychain that cannot be read counts as none.
    private func adoptStored() -> Bool {
        guard !isInvalidated, let stored = try? store.load(for: account),
              stored.token != credential.token, stored.token != storedToken else { return false }
        credential = stored
        storedToken = stored.token
        needsSave = false
        Self.log.notice("Account \(self.account.rawValue, privacy: .public): took the newer credential from the keychain")
        return true
    }

    private func save() {
        guard !isInvalidated else { return }
        do {
            try store.save(credential, for: account)
            storedToken = credential.token
            if needsSave { Self.log.notice("Saved the renewed credential of account \(self.account.rawValue, privacy: .public) on a later try") }
            needsSave = false
        } catch {
            // Logged once, not for every retry.
            if !needsSave {
                let status = (error as? KeychainError).map { String($0.status) } ?? "none"
                Self.log.error("Saving the renewed credential of account \(self.account.rawValue, privacy: .public) failed, keychain status \(status, privacy: .public)")
            }
            needsSave = true
        }
    }

    /// `reason` carries codes only, never a token or a response body.
    private func logFailure(_ reason: String) {
        Self.log.error("Renewing the token of account \(self.account.rawValue, privacy: .public) failed: \(reason, privacy: .public)")
    }
}

/// Its fields hold tokens, so a dump shows none of them.
extension TokenRenewer: CustomReflectable {
    public nonisolated var customMirror: Mirror { Mirror(self, children: [:], ancestorRepresentation: .suppressed) }
}
