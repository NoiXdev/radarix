import Foundation
import Security
import Synchronization
import Testing
@testable import RadarixKit

private let me = AccountID(rawValue: 42)
private let now = t0

private func credential(_ name: String, expiresIn seconds: TimeInterval) -> Credential {
    Credential(token: "access-\(name)", kind: .oauth, refreshToken: "refresh-\(name)", expiresAt: now.addingTimeInterval(seconds))
}

/// What GitHub hands out for the renewal called `name`: eight hours from now.
private func answer(_ name: String) -> OAuthToken {
    OAuthToken(accessToken: "access-\(name)", refreshToken: "refresh-\(name)", expiresAt: now.addingTimeInterval(28_800))
}

/// Answers refreshes first-in-first-out and records the refresh tokens it was given.
private final class RefreshStub: Sendable {
    private struct State {
        var calls: [String] = []
        var results: [Result<OAuthToken, any Error>]
    }

    private let state: Mutex<State>
    private let gate: Gate?
    /// Runs before each answer, for example to store another copy's credential meanwhile.
    private let onCall: @Sendable () -> Void

    init(_ results: Result<OAuthToken, any Error>..., gate: Gate? = nil, onCall: @escaping @Sendable () -> Void = {}) {
        state = Mutex(State(results: results))
        self.gate = gate
        self.onCall = onCall
    }

    var calls: [String] { state.withLock { $0.calls } }

    func refresh(_ token: String) async throws -> OAuthToken {
        state.withLock { $0.calls.append(token) }
        await gate?.pass()
        try Task.checkCancellation()
        onCall()
        return try state.withLock { $0.results.isEmpty ? .failure(URLError(.unknown)) : $0.results.removeFirst() }.get()
    }
}

private final class TestClock: Sendable {
    private let value = Mutex(now)
    var date: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
}

@MainActor
struct TokenRenewerTests {
    private let store = ScriptedCredentialStore()
    private let clock = TestClock()

    /// A renewer for `credential`, which is also what the store holds.
    private func makeRenewer(_ credential: Credential, _ stub: RefreshStub) throws -> TokenRenewer {
        try store.save(credential, for: me)
        let clock = clock
        return TokenRenewer(account: me, credential: credential, store: store, refresh: { try await stub.refresh($0) }, now: { clock.date })
    }

    @Test func freshTokenIsNotRenewed() async throws {
        let stub = RefreshStub(.success(answer("b")))
        #expect(try await makeRenewer(credential("a", expiresIn: 301), stub).token() == "access-a")
        // Nothing to renew with, however old the token is.
        let old = Credential(token: "old", kind: .oauth, expiresAt: now.addingTimeInterval(-60))
        let renewer = try makeRenewer(old, stub)
        #expect(try await renewer.token() == "old")
        #expect(try await renewer.renew(rejected: "old") == nil)
        // A refresh token without an expiry is not due either.
        #expect(try await makeRenewer(Credential(token: "a", kind: .oauth, refreshToken: "r"), stub).token() == "a")
        #expect(stub.calls.isEmpty)
    }

    @Test func dueTokenIsRenewedAndSaved() async throws {
        let stub = RefreshStub(.success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 300), stub)
        #expect(try await renewer.token() == "access-b")
        #expect(stub.calls == ["refresh-a"])
        #expect(try store.load(for: me) == answer("b").credential)
        #expect(try await renewer.token() == "access-b")
        #expect(stub.calls.count == 1)
    }

    @Test func concurrentCallersShareOneRenewal() async throws {
        let gate = Gate()
        let stub = RefreshStub(.success(answer("b")), gate: gate)
        let renewer = try makeRenewer(credential("a", expiresIn: -1), stub)
        let due = (0..<5).map { _ in Task { try await renewer.token() } }
        let rejected = (0..<5).map { _ in Task { try await renewer.renew(rejected: "access-a") } }
        await gate.waitForArrival()
        await gate.open()
        for task in due { #expect(try await task.value == "access-b") }
        for task in rejected { #expect(try await task.value == "access-b") }
        #expect(stub.calls == ["refresh-a"])
    }

    @Test func cancelledCallerDoesNotLoseTheRenewal() async throws {
        let gate = Gate()
        let stub = RefreshStub(.success(answer("b")), gate: gate)
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        let caller = Task { try await renewer.token() }
        await gate.waitForArrival()
        caller.cancel()
        await gate.open()
        _ = await caller.result
        // Joins the renewal should it still run.
        #expect(try await renewer.token() == "access-b")
        #expect(try store.load(for: me) == answer("b").credential)
        #expect(stub.calls == ["refresh-a"])
    }

    @Test func invalidatedRenewerSavesNothing() async throws {
        let gate = Gate()
        let stub = RefreshStub(.success(answer("b")), gate: gate)
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        let caller = Task { try await renewer.token() }
        await gate.waitForArrival()
        try store.delete(for: me)
        renewer.invalidate()
        await gate.open()
        _ = await caller.result
        _ = try? await renewer.token()
        #expect(try store.load(for: me) == nil)
        #expect(stub.calls == ["refresh-a"])
    }

    /// The rejected refresh of an ended session must not pick up the new sign-in.
    @Test func invalidatedRenewerAdoptsNothing() async throws {
        let gate = Gate()
        let stub = RefreshStub(.failure(DeviceFlowError.refreshRejected("bad_refresh_token")), gate: gate)
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        let caller = Task { try await renewer.token() }
        await gate.waitForArrival()
        try store.save(credential("new", expiresIn: 28_800), for: me)
        renewer.invalidate()
        await gate.open()
        _ = await caller.result
        #expect(try await renewer.token() == "access-a")
        #expect(try store.load(for: me) == credential("new", expiresIn: 28_800))
        #expect(stub.calls == ["refresh-a"])
    }

    @Test func invalidatedRenewerDropsItsFailedSave() async throws {
        let stub = RefreshStub(.success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        store.failSaves(with: KeychainError(status: errSecInteractionNotAllowed), times: 1)
        #expect(try await renewer.token() == "access-b")
        let new = credential("new", expiresIn: 28_800)
        try store.save(new, for: me)
        renewer.invalidate()
        #expect(try await renewer.token() == "access-b")
        #expect(try store.load(for: me) == new)
        try store.delete(for: me)
        #expect(try await renewer.token() == "access-b")
        #expect(try store.load(for: me) == nil)
    }

    @Test func failedSaveKeepsTheNewTokenAndRetries() async throws {
        let stub = RefreshStub(.success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        store.failSaves(with: KeychainError(status: errSecInteractionNotAllowed), times: 2)
        #expect(try await renewer.token() == "access-b")
        #expect(try store.load(for: me) == credential("a", expiresIn: 0))
        // The first retry fails too; the new token stays in use.
        #expect(try await renewer.token() == "access-b")
        #expect(try store.load(for: me) == credential("a", expiresIn: 0))
        #expect(try await renewer.token() == "access-b")
        #expect(try store.load(for: me) == answer("b").credential)
        #expect(stub.calls == ["refresh-a"])
    }

    /// The old pair still in the keychain is not another copy's credential.
    @Test func renewalAfterAFailedSaveUsesTheNewRefreshToken() async throws {
        let soon = OAuthToken(accessToken: "access-b", refreshToken: "refresh-b", expiresAt: now.addingTimeInterval(60))
        let stub = RefreshStub(.success(soon), .success(answer("c")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        store.failSaves(with: KeychainError(status: errSecInteractionNotAllowed), times: 2)
        #expect(try await renewer.token() == "access-b")
        #expect(try await renewer.token() == "access-c")
        #expect(stub.calls == ["refresh-a", "refresh-b"])
        #expect(try store.load(for: me) == answer("c").credential)
    }

    /// Another copy signed in again before the failed save was retried.
    @Test func retriedSaveDoesNotReplaceANewerCredential() async throws {
        let stub = RefreshStub(.success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        store.failSaves(with: KeychainError(status: errSecInteractionNotAllowed), times: 1)
        #expect(try await renewer.token() == "access-b")
        let newer = credential("newer", expiresIn: 28_800)
        try store.save(newer, for: me)
        #expect(try await renewer.token() == "access-newer")
        #expect(try store.load(for: me) == newer)
    }

    @Test func anotherCopysCredentialIsAdopted() async throws {
        let stub = RefreshStub(.success(answer("c")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        try store.save(credential("other", expiresIn: 28_800), for: me)
        #expect(try await renewer.token() == "access-other")
        #expect(stub.calls.isEmpty)

        // One that is itself due is renewed with its own refresh token.
        let second = try makeRenewer(credential("a", expiresIn: 0), stub)
        try store.save(credential("due", expiresIn: 10), for: me)
        #expect(try await second.token() == "access-c")
        #expect(stub.calls == ["refresh-due"])
        #expect(try store.load(for: me) == answer("c").credential)
    }

    @Test func credentialStoredDuringARejectedRefreshIsAdopted() async throws {
        let store = store
        let stub = RefreshStub(
            .failure(DeviceFlowError.refreshRejected("bad_refresh_token")),
            onCall: { try? store.save(credential("other", expiresIn: 28_800), for: me) })
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        #expect(try await renewer.token() == "access-other")
        #expect(stub.calls == ["refresh-a"])
    }

    @Test func unreadableKeychainDoesNotStopTheRenewal() async throws {
        let stub = RefreshStub(.success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        store.failLoads(for: me, with: KeychainError(status: errSecInteractionNotAllowed), times: 1)
        #expect(try await renewer.token() == "access-b")
        #expect(try store.load(for: me) == answer("b").credential)
    }

    @Test func rejectedRefreshIsUnauthorized() async throws {
        let stub = RefreshStub(.failure(DeviceFlowError.refreshRejected("bad_refresh_token")), .success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        await #expect(throws: GitHubError.unauthorized) { try await renewer.token() }
        // The refresh token is dead: no further request.
        await #expect(throws: GitHubError.unauthorized) { try await renewer.token() }
        await #expect(throws: GitHubError.unauthorized) { try await renewer.renew(rejected: "access-a") }
        #expect(stub.calls == ["refresh-a"])
        #expect(try store.load(for: me) == credential("a", expiresIn: 0))
    }

    @Test func offlineAtExpiryIsANetworkError() async throws {
        let stub = RefreshStub(
            .failure(URLError(.notConnectedToInternet)), .failure(DeviceFlowError.http(502)), .success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        await #expect {
            try await renewer.token()
        } throws: { error in
            if case GitHubError.network = error { return true }
            return false
        }
        clock.advance(30)
        await #expect(throws: GitHubError.http(502)) { try await renewer.token() }
        clock.advance(30)
        // Back online, the next request renews.
        #expect(try await renewer.token() == "access-b")
        #expect(stub.calls == ["refresh-a", "refresh-a", "refresh-a"])
    }

    @Test func earlyRenewalFailureKeepsTheCurrentToken() async throws {
        let stub = RefreshStub(.failure(URLError(.timedOut)), .failure(DeviceFlowError.http(429)), .success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 61), stub)
        #expect(try await renewer.token() == "access-a")
        clock.advance(30)
        #expect(try await renewer.token() == "access-a")
        clock.advance(30)
        #expect(try await renewer.token() == "access-b")
        #expect(stub.calls.count == 3)
    }

    @Test func failedRenewalIsNotRepeatedFor30Seconds() async throws {
        let stub = RefreshStub(.failure(DeviceFlowError.http(502)), .success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: 10), stub)
        // Not expired yet: the failure stays invisible, with and without a request.
        #expect(try await renewer.token() == "access-a")
        #expect(try await renewer.token() == "access-a")
        // A rejected token gets the remembered error.
        await #expect(throws: GitHubError.http(502)) { try await renewer.renew(rejected: "access-a") }
        clock.advance(29)
        // Expired by now.
        await #expect(throws: GitHubError.http(502)) { try await renewer.token() }
        #expect(stub.calls == ["refresh-a"])
        clock.advance(1)
        #expect(try await renewer.token() == "access-b")
        #expect(stub.calls == ["refresh-a", "refresh-a"])
    }

    @Test func recentFailureDoesNotBlockAnotherCopysCredential() async throws {
        let stub = RefreshStub(.failure(URLError(.notConnectedToInternet)))
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        await #expect(throws: GitHubError.self) { try await renewer.token() }
        try store.save(credential("other", expiresIn: 28_800), for: me)
        #expect(try await renewer.token() == "access-other")
        #expect(stub.calls == ["refresh-a"])
    }

    /// A clock set back must not stretch the pause.
    @Test func clockSetBackDoesNotBlockTheRenewal() async throws {
        let stub = RefreshStub(.failure(URLError(.timedOut)), .success(answer("b")))
        let renewer = try makeRenewer(credential("a", expiresIn: -7200), stub)
        await #expect(throws: GitHubError.self) { try await renewer.token() }
        clock.advance(-3600)
        #expect(try await renewer.token() == "access-b")
    }

    @Test func credentialStoredDuringARefreshWins() async throws {
        let store = store
        let other = credential("other", expiresIn: 28_800)
        let stub = RefreshStub(.success(answer("b")), onCall: { try? store.save(other, for: me) })
        let renewer = try makeRenewer(credential("a", expiresIn: 0), stub)
        #expect(try await renewer.token() == "access-other")
        #expect(try store.load(for: me) == other)
        #expect(stub.calls == ["refresh-a"])
    }

    @Test func staleRejectionReturnsTheCurrentToken() async throws {
        let stub = RefreshStub(.success(answer("b")))
        // A wrong clock: GitHub rejects a token that looks fresh.
        let renewer = try makeRenewer(credential("a", expiresIn: 28_800), stub)
        #expect(try await renewer.renew(rejected: "access-a") == "access-b")
        // A request sent with the old token comes back late.
        #expect(try await renewer.renew(rejected: "access-a") == "access-b")
        #expect(stub.calls == ["refresh-a"])
    }
}
