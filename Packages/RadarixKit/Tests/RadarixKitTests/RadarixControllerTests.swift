import Foundation
import Synchronization
import Testing
@testable import RadarixKit

private let me = AccountID(rawValue: 42)
private let user = OwnerRef(login: "o", kind: .user)
private let repoA = RepoRef.fixture(id: 1, name: "a")
private let repoB = RepoRef.fixture(id: 2, name: "b")
/// Local clock, deliberately different from every server timestamp.
private let localNow = t0.addingTimeInterval(600)

private final class TestClock: Sendable {
    private let value: Mutex<Date>
    init(_ date: Date) { value = Mutex(date) }
    var now: Date {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

private final class TokenLog: Sendable {
    private let value = Mutex<[String]>([])
    var tokens: [String] { value.withLock { $0 } }
    func append(_ token: String) { value.withLock { $0.append(token) } }
}

/// Temp `FileStore`, in-memory credentials and one stub API shared by every controller it makes.
@MainActor
private final class Harness {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let credentials = ScriptedCredentialStore()
    let api = StubGitHubAPI()
    let clock = TestClock(localNow)
    let tokens = TokenLog()
    var store: FileStore { FileStore(directory: directory) }

    func makeController(clientID: String = "client-id") -> RadarixController {
        let api = api, tokens = tokens, clock = clock
        return RadarixController(
            store: store, credentials: credentials,
            makeAPI: { credential, _ in
                tokens.append(credential.token)
                return api
            },
            oauthClientID: clientID, now: { clock.now })
    }

    /// A signed-in session on disk: settings, credential and the given account. `owners()` answers owner "o".
    func seed(_ account: AccountData, kind: CredentialKind = .oauth) async throws {
        await api.setOwners(.success([user]))
        var settings = AppSettings()
        settings.accountIDs = [account.accountID]
        try store.saveSettings(settings)
        try store.saveAccount(account)
        try credentials.save(Credential(token: "stored-token", kind: kind), for: account.accountID)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private func record(_ number: Int, _ attention: Attention, repo: RepoRef = repoA, updatedAt: Date = t1) -> ItemRecord {
    ItemRecord(
        item: .fixture(repo: repo.id.rawValue, number: number, commentCount: 3, createdAt: t0, updatedAt: updatedAt),
        attention: attention, seenAt: attention == .seen ? t0 : nil, commentsAtSeen: 0)
}

/// Account 42 ("me") watching every repo of owner "o", with baselined repos.
private func account(_ states: [RepoRef: [ItemRecord]] = [:]) -> AccountData {
    var a = AccountData(accountID: me, login: "me")
    a.watch.owners["o"] = .all(excluded: [])
    for (repo, records) in states {
        a.repos[repo.id] = RepoState(
            repo: repo, baselineAt: t0, highWaterMark: t1,
            records: Dictionary(uniqueKeysWithValues: records.map { ($0.item.key.number, $0) }))
    }
    return a
}

private func key(_ number: Int, _ repo: RepoRef = repoA) -> ItemKey { ItemKey(repo: repo.id, number: number) }

/// The single-account view these tests were written against, read from the only session.
private extension RadarixController {
    var auth: AuthState {
        guard let session = sessions.first else { return .signedOut }
        return switch session.auth {
        case .ok: .signedIn(login: session.login)
        case .needsReauth: .needsReauth(login: session.login)
        }
    }
    var account: AccountData? { sessions.first?.account }
    var credentialKind: CredentialKind? { sessions.first?.credentialKind }
    var owners: [OwnerRef] { sessions.first?.owners ?? [] }
    var availableRepos: [String: [RepoRef]] { sessions.first?.account.available ?? [:] }
    var lastReport: SyncReport? { sessions.first?.lastReport }
    var syncProblem: SyncProblem? { sessions.first?.syncProblem }
}

@MainActor
private final class Counter {
    var value = 0
}

@MainActor
struct RadarixControllerTests {
    @Test func signInWithTokenStoresCredentialAndSyncs() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        await h.api.setOwners(.success([user]))
        let controller = h.makeController()

        try await controller.addAccount(token: "pat-123", kind: .personalToken)

        // One API checks the token, one belongs to the session.
        #expect(h.tokens.tokens == ["pat-123", "pat-123"])
        #expect(try h.credentials.load(for: me) == Credential(token: "pat-123", kind: .personalToken))
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.credentialKind == .personalToken)
        #expect(controller.settings.accountIDs == [me])
        #expect(try h.store.loadSettings().accountIDs == [me])
        #expect(controller.owners == [user])
        #expect(controller.lastSyncAt == localNow)
        #expect(!controller.isSyncing)
        // A fresh account watches nothing: the sync asked for owners but fetched no repos.
        #expect(await h.api.calls == [.viewer, .owners])
        #expect(controller.account?.accountID == me)
        #expect(try h.store.loadAccount(me) == controller.account)
    }

    @Test func signInFailureStoresNothing() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        await h.api.setViewer(.failure(.unauthorized))
        let controller = h.makeController()

        await #expect(throws: GitHubError.unauthorized) {
            try await controller.addAccount(token: "bad", kind: .personalToken)
        }
        #expect(controller.auth == .signedOut)
        #expect(controller.credentialKind == nil)
        #expect(try h.credentials.load(for: me) == nil)
        #expect(try h.store.loadAccount(me) == nil)
        #expect(controller.settings.accountIDs.isEmpty)
    }

    @Test func switchingCredentialKindKeepsAccountData() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        await h.api.setOwners(.success([user]))
        let controller = h.makeController()
        try await controller.addAccount(token: "oauth-token", kind: .oauth)
        #expect(controller.credentialKind == .oauth)

        await h.api.scriptRepositories("o", .success(.fresh([repoA])))
        await h.api.scriptItems(repoA, .success(.fresh([.fixture(number: 1, updatedAt: t1), .fixture(number: 2, updatedAt: t1)])))
        controller.setOwnerMode(.all(excluded: []), for: "o", in: me)
        controller.setNotifications(false, for: repoA.id, in: me)
        await controller.pendingRefresh?.value
        let before = try #require(controller.account)
        #expect(before.repos[repoA.id]?.records.count == 2)

        try controller.removeAccount(me)
        #expect(controller.credentialKind == nil)
        try await controller.addAccount(token: "pat-456", kind: .personalToken)

        #expect(controller.credentialKind == .personalToken)
        #expect(try h.credentials.load(for: me) == Credential(token: "pat-456", kind: .personalToken))
        #expect(controller.account?.watch == before.watch)
        #expect(controller.account?.watch.notificationsOff == [repoA.id])
        #expect(controller.account?.repos[repoA.id]?.records == before.repos[repoA.id]?.records)
    }

    @Test func signOutKeepsDataResetAllDeletesIt() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        await h.api.setOwners(.success([user]))
        let controller = h.makeController()
        try await controller.addAccount(token: "t", kind: .oauth)
        controller.setOwnerMode(.all(excluded: []), for: "o", in: me)
        await controller.pendingRefresh?.value

        try controller.removeAccount(me)
        #expect(controller.auth == .signedOut)
        #expect(controller.account == nil)
        #expect(controller.owners.isEmpty)
        #expect(controller.availableRepos.isEmpty)
        #expect(controller.lastReport == nil)
        #expect(try h.credentials.load(for: me) == nil)
        #expect(try h.store.loadAccount(me)?.watch.owners["o"] == .all(excluded: []))
        // Removing drops the account from the list; its file stays.
        #expect(try h.store.loadSettings().accountIDs.isEmpty)

        try await controller.addAccount(token: "t", kind: .oauth)
        controller.updateSettings { $0.botDisplay = .hidden }
        try controller.resetAllData()
        #expect(controller.auth == .signedOut)
        #expect(controller.account == nil)
        #expect(controller.credentialKind == nil)
        #expect(controller.settings == AppSettings())
        #expect(try h.credentials.load(for: me) == nil)
        #expect(try h.store.loadAccount(me) == nil)
        #expect(!FileManager.default.fileExists(atPath: h.directory.path))
    }

    @Test func resetAllDataRemovesCredentialsOfEveryAccount() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let other = AccountID(rawValue: 999)
        try await h.seed(account())
        try h.credentials.save(Credential(token: "other", kind: .personalToken), for: other)
        let controller = h.makeController()
        try controller.resetAllData()
        #expect(try h.credentials.load(for: me) == nil)
        #expect(try h.credentials.load(for: other) == nil)
    }

    @Test func resetWhileSignedOutWipesFiles() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        let controller = h.makeController()
        #expect(controller.auth == .signedOut)
        try controller.resetAllData()
        #expect(controller.auth == .signedOut)
        #expect(try h.credentials.load(for: me) == nil)
        #expect(!FileManager.default.fileExists(atPath: h.directory.path))
    }

    @Test func restoreSessionShowsStoredDataWithoutViewerCall() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]), kind: .personalToken)
        // Offline: the sync fails, the stored data is still shown.
        await h.api.setOwners(.failure(.network("offline")))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.credentialKind == .personalToken)
        #expect(h.tokens.tokens == ["stored-token"])
        #expect(await h.api.calls == [.owners])
        #expect(controller.records(in: nil).map(\.item.key) == [key(1)])
    }

    @Test func restoreSessionWithoutCredentialOrAccountFile() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let empty = h.makeController()
        await empty.restoreSessions()
        #expect(empty.auth == .signedOut)

        // Credential but no account file: signs in with the stored credential.
        var settings = AppSettings()
        settings.accountIDs = [me]
        try h.store.saveSettings(settings)
        try h.credentials.save(Credential(token: "stored-token", kind: .oauth), for: me)
        let controller = h.makeController()
        await controller.restoreSessions()
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.credentialKind == .oauth)
        #expect(try h.store.loadAccount(me) != nil)

        // That sign-in failing leaves everything in place.
        try h.store.resetAll()
        try h.store.saveSettings(settings)
        await h.api.setViewer(.failure(.network("offline")))
        let offline = h.makeController()
        await offline.restoreSessions()
        #expect(offline.auth == .signedOut)
        #expect(try h.credentials.load(for: me) != nil)
    }

    @Test func unauthorizedDuringSyncMovesToNeedsReauth() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.scriptRepositories("o", .failure(.unauthorized))
        await h.api.setViewer(.failure(.unauthorized))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.auth == .needsReauth(login: "me"))
        #expect(controller.lastReport?.needsReauth == true)
        #expect(try h.credentials.load(for: me) != nil)
        #expect(controller.account?.repos[repoA.id] != nil)

        await h.api.resetCalls()
        await controller.refresh()
        #expect(await h.api.calls.isEmpty)
    }

    @Test func singleUnauthorizedIsConfirmedFirst() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.scriptRepositories("o", .failure(.unauthorized))
        let controller = h.makeController()

        await controller.restoreSessions()

        // GitHub accepts the credential again: the 401 was a stray one.
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.lastReport?.needsReauth == false)
        #expect(controller.lastReport?.unconfirmedRejection == true)
        #expect(controller.lastReport?.isComplete == false)
        #expect(controller.lastSyncAt == nil)
        #expect(await h.api.calls.contains(.viewer))

        await h.api.resetCalls()
        await controller.refresh()
        #expect(!(await h.api.calls.isEmpty))
    }

    @Test func confirmedUnauthorizedNeedsReauth() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.scriptRepositories("o", .failure(.unauthorized))
        await h.api.setViewer(.failure(.unauthorized))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.auth == .needsReauth(login: "me"))
        #expect(controller.lastReport?.needsReauth == true)
    }

    @Test func addAccountRenewsAccountThatNeedsSignIn() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.scriptRepositories("o", .failure(.unauthorized))
        await h.api.setViewer(.failure(.unauthorized))
        let controller = h.makeController()
        await controller.restoreSessions()
        #expect(controller.auth == .needsReauth(login: "me"))

        await h.api.setViewer(.success(Viewer(id: me, login: "me")))
        let added = try await controller.addAccount(token: "pat-new", kind: .personalToken)

        #expect(!added.isNew)
        #expect(added.renewsSignIn)
    }

    @Test func addAccountOnHealthyAccountDoesNotRenew() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.scriptRepositories("o", .success(.fresh([repoA])))
        let controller = h.makeController()
        await controller.restoreSessions()

        let added = try await controller.addAccount(token: "pat-new", kind: .personalToken)

        #expect(!added.isNew)
        #expect(!added.renewsSignIn)
    }

    @Test func unauthorizedOwnersWhileOfflineStaysSignedIn() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        let controller = h.makeController()
        await controller.restoreSessions()

        await h.api.setOwners(.failure(.unauthorized))
        await h.api.setViewer(.failure(.network("offline")))
        await h.api.resetCalls()
        await controller.refresh()

        #expect(controller.auth == .signedIn(login: "me"))
        #expect(await h.api.calls == [.owners, .viewer])
    }

    @Test func repoRefreshUnauthorizedIsConfirmedFirst() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.scriptRepositories("o", .success(.fresh([repoA])))
        let controller = h.makeController()
        await controller.restoreSessions()
        await h.api.scriptItems(repoA, .failure(.unauthorized), .failure(.unauthorized))
        await h.api.resetCalls()

        await controller.refresh(repo: repoA.id)

        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.lastReport?.needsReauth != true)
        #expect(await h.api.calls.contains(.viewer))

        await h.api.setViewer(.failure(.unauthorized))
        await controller.refresh(repo: repoA.id)
        #expect(controller.auth == .needsReauth(login: "me"))
    }

    @Test func ownersErrorsFollowTheRules() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        await h.api.setOwners(.failure(.network("offline")))
        let controller = h.makeController()

        // No owners known yet: the sync is skipped.
        await controller.restoreSessions()
        #expect(await h.api.calls == [.owners])
        #expect(controller.lastSyncAt == nil)

        // Owners known: a later failure syncs with the previous ones.
        await h.api.setOwners(.success([user]))
        await controller.refresh()
        await h.api.setOwners(.failure(.network("offline")))
        await h.api.resetCalls()
        await controller.refresh()
        #expect(controller.owners == [user])
        #expect(await h.api.calls == [.owners, .repositories(owner: "o")])

        // Unauthorized owners call: needs reauth, no sync.
        await h.api.setOwners(.failure(.unauthorized))
        await h.api.setViewer(.failure(.unauthorized))
        await h.api.resetCalls()
        await controller.refresh()
        #expect(controller.auth == .needsReauth(login: "me"))
        #expect(await h.api.calls == [.owners, .viewer])
    }

    @Test func refreshSkippedWhileRateLimited() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        let resetAt = localNow.addingTimeInterval(900)
        await h.api.setOwners(.failure(.rateLimited(resetAt: resetAt)))
        let controller = h.makeController()
        await controller.restoreSessions()
        await h.api.setOwners(.success([user]))

        await h.api.resetCalls()
        h.clock.now = resetAt.addingTimeInterval(-1)
        await controller.refresh()
        #expect(await h.api.calls.isEmpty)

        // A rate limit reported by the sync itself.
        h.clock.now = resetAt
        await h.api.scriptRepositories("o", .failure(.rateLimited(resetAt: resetAt.addingTimeInterval(900))))
        await controller.refresh()
        #expect(await h.api.calls == [.owners, .repositories(owner: "o")])
        #expect(controller.lastReport?.rateLimitedUntil == resetAt.addingTimeInterval(900))

        await h.api.resetCalls()
        h.clock.now = resetAt.addingTimeInterval(899)
        await controller.refresh()
        #expect(await h.api.calls.isEmpty)
    }

    @Test func refreshDoesNothingWhenSignedOut() async {
        let h = Harness()
        defer { h.cleanUp() }
        let controller = h.makeController()
        await controller.refresh()
        #expect(await h.api.calls.isEmpty)
        #expect(controller.lastSyncAt == nil)
    }

    @Test func markSeenPersists() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new, updatedAt: t2), record(2, .updated)]]))
        let controller = h.makeController()
        await controller.restoreSessions()

        controller.markSeen(key(1))
        controller.markSeen(key(99))

        let seen = try #require(controller.records(in: repoA.id).first { $0.item.key == key(1) })
        #expect(seen.attention == .seen)
        // Server time of the item, never the local clock.
        #expect(seen.seenAt == t2)
        #expect(seen.commentsAtSeen == 3)

        let reloaded = h.makeController()
        await reloaded.restoreSessions()
        #expect(reloaded.records(in: repoA.id).first { $0.item.key == key(1) }?.attention == .seen)
        #expect(reloaded.records(in: repoA.id).first { $0.item.key == key(2) }?.attention == .updated)
    }

    @Test func markAllSeenClearsCounts() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([
            repoA: [record(1, .new), record(2, .updated), record(3, .seen)],
            repoB: [record(1, .new, repo: repoB)],
        ]))
        let controller = h.makeController()
        await controller.restoreSessions()
        #expect(controller.counts(in: nil) == AttentionCounts(new: 2, updated: 1))
        #expect(controller.counts(in: repoB.id) == AttentionCounts(new: 1, updated: 0))
        #expect(controller.records(in: nil).count == 4)

        controller.markRepoSeen(repoB.id)
        #expect(controller.counts(in: repoB.id).total == 0)
        #expect(controller.counts(in: nil) == AttentionCounts(new: 1, updated: 1))

        controller.markAllSeen()
        #expect(controller.counts(in: nil).total == 0)
        #expect(try h.store.loadAccount(me)?.repos.values.allSatisfy { $0.records.values.allSatisfy { $0.attention == .seen } } == true)

        controller.markUnseen(key(3))
        #expect(controller.counts(in: repoA.id) == AttentionCounts(new: 0, updated: 1))
    }

    @Test func deviceFlowWithoutClientIDThrowsNotConfigured() async {
        let h = Harness()
        defer { h.cleanUp() }
        let controller = h.makeController(clientID: "")
        await #expect(throws: DeviceFlowError.notConfigured) {
            _ = try await controller.startDeviceFlow()
        }
    }

    // MARK: Stats

    @Test func notModifiedKeepsStats() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        var seeded = account()
        seeded.available = ["o": [repoA]]
        seeded.stats[repoA.id] = RepoStats(stars: 5, forks: 2, language: "Swift")
        try await h.seed(seeded)
        await h.api.scriptListings("o", .success(.notModified))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.account?.stats == seeded.stats)
        #expect(controller.repoStats(repoA.id)?.stars == 5)
        #expect(try h.store.loadAccount(me)?.stats == seeded.stats)
    }

    @Test func freshStatsAreSaved() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        var seeded = account()
        seeded.available = ["o": [repoA]]
        seeded.stats[repoA.id] = RepoStats(stars: 5)
        try await h.seed(seeded)
        await h.api.scriptListings("o", .success(.fresh([RepoListing(ref: repoA, stats: RepoStats(stars: 6, openIssuesAndPulls: 3))])))
        let controller = h.makeController()

        await controller.restoreSessions()

        let expected = [repoA.id: RepoStats(stars: 6, openIssuesAndPulls: 3)]
        #expect(controller.account?.stats == expected)
        #expect(try h.store.loadAccount(me)?.stats == expected)
    }

    @Test func stopBranchSavesFreshStats() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let second = OwnerRef(login: "p", kind: .user)
        var seeded = account()
        seeded.watch.owners["p"] = .all(excluded: [])
        seeded.stats[repoA.id] = RepoStats(stars: 5)
        try await h.seed(seeded)
        await h.api.setOwners(.success([user, second]))
        let resetAt = localNow.addingTimeInterval(900)
        await h.api.scriptListings("o", .success(.fresh([RepoListing(ref: repoA, stats: RepoStats(stars: 6))])))
        await h.api.scriptListings("p", .failure(.rateLimited(resetAt: resetAt)))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.lastReport?.rateLimitedUntil == resetAt)
        let expected = [repoA.id: RepoStats(stars: 6)]
        #expect(controller.account?.stats == expected)
        #expect(try h.store.loadAccount(me)?.stats == expected)
    }

    @Test func statsOfUnlistedReposArePruned() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        var seeded = account()
        seeded.available = ["o": [repoA, repoB]]
        seeded.stats = [repoA.id: RepoStats(stars: 1), repoB.id: RepoStats(stars: 2)]
        try await h.seed(seeded)
        await h.api.scriptListings("o", .success(.fresh([RepoListing(ref: repoA, stats: RepoStats(stars: 1))])))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(Set(controller.account?.stats.keys ?? [:].keys) == [repoA.id])
        #expect(try h.store.loadAccount(me)?.stats.keys.sorted { $0.rawValue < $1.rawValue } == [repoA.id])
    }

    @Test func markSeenDuringSyncSurvives() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new), record(2, .new)]]))
        await h.api.scriptRepositories("o", .success(.fresh([repoA])))
        await h.api.holdItems(repoA)
        let controller = h.makeController()

        let restoring = Task { await controller.restoreSessions() }
        await h.api.waitForHeldItems()
        #expect(controller.isSyncing)
        controller.markSeen(key(1))
        controller.setNotifications(false, for: repoA.id, in: me)
        await h.api.releaseItems()
        await restoring.value

        #expect(!controller.isSyncing)
        #expect(controller.records(in: repoA.id).first { $0.item.key == key(1) }?.attention == .seen)
        #expect(controller.records(in: repoA.id).first { $0.item.key == key(2) }?.attention == .new)
        #expect(controller.account?.watch.notificationsOff == [repoA.id])
        let stored = try h.store.loadAccount(me)
        #expect(stored?.repos[repoA.id]?.records[1]?.attention == .seen)
        #expect(stored?.watch.notificationsOff == [repoA.id])
    }

    @Test func markSeenDuringSyncYieldsToNewerVersion() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .updated, updatedAt: t1)]]))
        await h.api.scriptRepositories("o", .success(.fresh([repoA])))
        // The sync finds a newer version of item 1 than the one the user marks seen.
        await h.api.scriptItems(repoA, .success(.fresh([.fixture(number: 1, commentCount: 4, createdAt: t0, updatedAt: t2)])))
        await h.api.holdItems(repoA)
        let controller = h.makeController()

        let restoring = Task { await controller.restoreSessions() }
        await h.api.waitForHeldItems()
        controller.markSeen(key(1))
        #expect(controller.records(in: repoA.id).first?.attention == .seen)
        await h.api.releaseItems()
        await restoring.value

        // Re-applying the mark would hide a real update: the record keeps what the sync found.
        let synced = try #require(controller.records(in: repoA.id).first { $0.item.key == key(1) })
        #expect(synced.attention == .updated)
        #expect(synced.item.updatedAt == t2)
        #expect(try h.store.loadAccount(me)?.repos[repoA.id]?.records[1]?.attention == .updated)
    }

    @Test func ownersNetworkErrorSetsOfflineProblem() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.setOwners(.failure(.network("offline")))
        let controller = h.makeController()
        #expect(controller.syncProblem == nil)

        // Offline launch: no owners known, the sync is skipped, the stored data stays.
        await controller.restoreSessions()
        #expect(controller.syncProblem == .offline)
        #expect(controller.records(in: nil).count == 1)

        // Owners known: the sync falls back to them and still reports the owners failure.
        await h.api.setOwners(.success([user]))
        await controller.refresh()
        #expect(controller.syncProblem == nil)
        await h.api.setOwners(.failure(.network("offline")))
        await controller.refresh()
        #expect(controller.syncProblem == .offline)

        try controller.removeAccount(me)
        #expect(controller.syncProblem == nil)
    }

    @Test func ownersRateLimitSetsRateLimitedProblem() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        let resetAt = localNow.addingTimeInterval(900)
        await h.api.setOwners(.failure(.rateLimited(resetAt: resetAt)))
        let controller = h.makeController()

        await controller.restoreSessions()
        #expect(controller.syncProblem == .rateLimited(until: resetAt))

        // A rate limit the engine reports is a problem too.
        h.clock.now = resetAt
        await h.api.setOwners(.success([user]))
        let later = resetAt.addingTimeInterval(900)
        await h.api.scriptRepositories("o", .failure(.rateLimited(resetAt: later)))
        await controller.refresh()
        #expect(controller.syncProblem == .rateLimited(until: later))
    }

    @Test func completedSyncClearsProblem() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        await h.api.setOwners(.failure(.network("offline")))
        let controller = h.makeController()
        await controller.restoreSessions()
        #expect(controller.syncProblem == .offline)

        await h.api.setOwners(.success([user]))
        await controller.refresh()
        #expect(controller.syncProblem == nil)
        #expect(controller.lastSyncAt == localNow)
    }

    @Test func lastSyncAtOnlyAfterCompletedSync() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .seen, updatedAt: t1)]]))
        let resetAt = localNow.addingTimeInterval(900)
        await h.api.scriptRepositories("o", .failure(.rateLimited(resetAt: resetAt)))
        let controller = h.makeController()

        // Stopped by a rate limit.
        await controller.restoreSessions()
        #expect(controller.lastReport?.rateLimitedUntil == resetAt)
        #expect(controller.lastSyncAt == nil)

        // Cancelled: the activity probe for item 1 cancels the sync's task.
        h.clock.now = resetAt
        await h.api.scriptRepositories("o", .success(.fresh([repoA])))
        await h.api.scriptItems(repoA, .success(.fresh([.fixture(number: 1, createdAt: t0, updatedAt: t2)])))
        await h.api.cancelTaskOnActivity(1)
        // Its own task, so cancelling it leaves the test's task alone.
        await Task { await controller.refresh() }.value
        #expect(controller.lastReport?.wasCancelled == true)
        #expect(controller.lastSyncAt == nil)

        // Completed.
        await controller.refresh()
        #expect(controller.lastReport?.wasCancelled == false)
        #expect(controller.lastSyncAt == resetAt)
    }

    @Test func offlineFallbackSyncKeepsLastSyncAt() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .seen)]]))
        let controller = h.makeController()
        await controller.restoreSessions()
        #expect(controller.lastSyncAt == localNow)

        // Owners are known; the owners call fails, the engine still completes on the known owners.
        let later = localNow.addingTimeInterval(300)
        h.clock.now = later
        await h.api.setOwners(.failure(.network("offline")))
        await controller.refresh()
        #expect(controller.lastReport?.isComplete == true)
        #expect(controller.syncProblem == .offline)
        #expect(controller.lastSyncAt == localNow)
    }

    @Test func lockedKeychainIsRetriedOnRefresh() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        h.credentials.failLoads(for: me, with: KeychainError(status: -25308), times: 1)
        let controller = h.makeController()

        await controller.restoreSessions()
        #expect(controller.auth == .needsReauth(login: "me"))

        await controller.refresh()
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.credentialKind == .oauth)
        #expect(await h.api.calls.contains(.owners))
    }

    @Test func deniedKeychainIsNotRetried() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        h.credentials.failLoads(for: me, with: KeychainError(status: -128), times: 1)
        let controller = h.makeController()

        await controller.restoreSessions()
        await controller.refresh()
        await controller.refresh()

        #expect(h.credentials.loadCount(for: me) == 1)
        #expect(controller.auth == .needsReauth(login: "me"))
    }

    @Test func stillLockedKeepsRetrying() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        h.credentials.failLoads(for: me, with: KeychainError(status: -25308), times: 2)
        let controller = h.makeController()

        await controller.restoreSessions()
        await controller.refresh()
        #expect(controller.auth == .needsReauth(login: "me"))

        await controller.refresh()
        #expect(controller.auth == .signedIn(login: "me"))
    }

    @Test func signInDuringRetryWins() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account())
        h.credentials.failLoads(for: me, with: KeychainError(status: -25308), times: 1)
        let controller = h.makeController()
        await controller.restoreSessions()

        try await controller.addAccount(token: "pat-new", kind: .personalToken)
        await controller.refresh()

        #expect(controller.credentialKind == .personalToken)
        #expect(try h.credentials.load(for: me) == Credential(token: "pat-new", kind: .personalToken))
    }

    @Test func keychainErrorTemporaryStatuses() {
        #expect(KeychainError(status: -25308).isTemporary)
        #expect(KeychainError(status: -25291).isTemporary)
        for status: OSStatus in [-128, -25293, -25300] { #expect(!KeychainError(status: status).isTemporary) }
    }

    @Test func needsReauthClearsOfflineProblem() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .seen)]]))
        let controller = h.makeController()
        await controller.restoreSessions()

        await h.api.setOwners(.failure(.network("offline")))
        await controller.refresh()
        #expect(controller.syncProblem == .offline)

        // Owners fall back to the known list, then the engine meets a 401.
        await h.api.scriptRepositories("o", .failure(.unauthorized))
        await h.api.setViewer(.failure(.unauthorized))
        await controller.refresh()
        #expect(controller.auth == .needsReauth(login: "me"))
        #expect(controller.syncProblem == nil)
    }

    @Test func ownerModeChangeTriggersSync() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        await h.api.setOwners(.success([user]))
        let controller = h.makeController()
        try await controller.addAccount(token: "t", kind: .oauth)
        #expect(controller.availableRepos.isEmpty)

        await h.api.scriptRepositories("o", .success(.fresh([repoA, repoB])))
        await h.api.scriptItems(repoA, .success(.fresh([])))
        await h.api.scriptItems(repoB, .success(.fresh([])))
        controller.setOwnerMode(.all(excluded: []), for: "o", in: me)
        #expect(try h.store.loadAccount(me)?.watch.owners["o"] == .all(excluded: []))
        await controller.pendingRefresh?.value

        #expect(controller.availableRepos["o"] == [repoA, repoB])
        #expect(controller.account?.repos[repoA.id]?.baselineAt == localNow)
        #expect(controller.account?.repos[repoB.id]?.baselineAt == localNow)
    }

    @Test func watchChangeDuringSyncRunsOneMoreSync() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: []]))
        await h.api.scriptRepositories("o", .success(.fresh([repoA])), .success(.fresh([repoA])))
        await h.api.holdItems(repoA)
        let controller = h.makeController()

        let restoring = Task { await controller.restoreSessions() }
        await h.api.waitForHeldItems()
        controller.setShowArchived(true, in: me)
        await h.api.releaseItems()
        await restoring.value
        await controller.pendingRefresh?.value

        let repoCalls = await h.api.calls.filter { $0 == .repositories(owner: "o") }
        #expect(repoCalls.count == 2)
        #expect(controller.account?.watch.showArchived == true)
    }

    // MARK: Widget snapshot

    @Test func syncWritesSnapshotAndNotifies() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let bot = ItemRecord(
            item: .fixture(number: 3, author: "dependabot[bot]", updatedAt: t2), attention: .new, seenAt: nil, commentsAtSeen: 0)
        try await h.seed(account([repoA: [record(1, .new), record(2, .seen), bot]]))
        let controller = h.makeController()
        let written = Counter()
        controller.onSnapshotWritten = { written.value += 1 }

        await controller.restoreSessions()

        let snapshot = try #require(try h.store.loadSnapshot())
        #expect(written.value > 0)
        #expect(snapshot.status == .ok)
        #expect(snapshot.logins == ["me"])
        #expect(snapshot.syncedAt == controller.lastSyncAt)
        #expect(snapshot.repos.map(\.id) == [repoA.id])
        #expect(snapshot.repos.first?.newCount == 2)
        #expect(snapshot.repos.first?.items.map(\.key) == [key(3), key(1)])

        // A settings change rewrites it.
        let before = written.value
        controller.updateSettings { $0.botDisplay = .hidden }
        #expect(written.value == before + 1)
        #expect(try h.store.loadSnapshot()?.repos.first?.items.map(\.key) == [key(1)])
    }

    @Test func markSeenUpdatesSnapshot() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new), record(2, .updated)]]))
        let controller = h.makeController()
        await controller.restoreSessions()
        let written = Counter()
        controller.onSnapshotWritten = { written.value += 1 }

        controller.markSeen(key(1))

        #expect(written.value == 1)
        let entry = try #require(try h.store.loadSnapshot()?.repos.first)
        #expect(entry.newCount == 0)
        #expect(entry.updatedCount == 1)
        #expect(entry.items.map(\.key) == [key(2)])
    }

    @Test func signOutWritesSignedOutSnapshot() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        let controller = h.makeController()
        await controller.restoreSessions()
        #expect(try h.store.loadSnapshot()?.status == .ok)
        let written = Counter()
        controller.onSnapshotWritten = { written.value += 1 }

        try controller.removeAccount(me)

        #expect(written.value == 1)
        #expect(try h.store.loadSnapshot() == .signedOut)

        // A launch without a credential also writes the signed-out snapshot.
        try h.store.removeSnapshot()
        let relaunched = h.makeController()
        await relaunched.restoreSessions()
        #expect(relaunched.auth == .signedOut)
        #expect(try h.store.loadSnapshot() == .signedOut)
    }

    @Test func restoreWithFailingSignInWritesSignedOutSnapshot() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        var settings = AppSettings()
        settings.accountIDs = [me]
        try h.store.saveSettings(settings)
        try h.credentials.save(Credential(token: "stored-token", kind: .oauth), for: me)
        await h.api.setViewer(.failure(.network("offline")))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.auth == .signedOut)
        #expect(try h.store.loadSnapshot() == .signedOut)
    }

    @Test func resetRemovesSnapshot() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        let controller = h.makeController()
        await controller.restoreSessions()
        #expect(try h.store.loadSnapshot() != nil)
        let written = Counter()
        controller.onSnapshotWritten = { written.value += 1 }

        try controller.resetAllData()

        #expect(try h.store.loadSnapshot() == nil)
        #expect(!FileManager.default.fileExists(atPath: h.directory.path))
        // The widget is told to reload into its signed-out state.
        #expect(written.value == 1)
    }

    @Test func needsReauthSnapshotStatus() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        await h.api.scriptRepositories("o", .failure(.unauthorized))
        await h.api.setViewer(.failure(.unauthorized))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.auth == .needsReauth(login: "me"))
        let snapshot = try #require(try h.store.loadSnapshot())
        #expect(snapshot.status == .needsReauth)
        #expect(snapshot.logins == ["me"])
        #expect(snapshot.repos.first?.newCount == 1)

        // An unauthorized owners call changes the status without saving the account.
        try h.store.removeSnapshot()
        await h.api.setOwners(.failure(.unauthorized))
        let other = h.makeController()
        await other.restoreSessions()
        #expect(other.auth == .needsReauth(login: "me"))
        #expect(try h.store.loadSnapshot()?.status == .needsReauth)
    }

    @Test func unchangedSyncsReloadOnce() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        let controller = h.makeController()
        await controller.restoreSessions()
        let written = Counter()
        controller.onSnapshotWritten = { written.value += 1 }

        // Two syncs that change nothing: the file gets the new time, the widget is not reloaded.
        h.clock.now = localNow.addingTimeInterval(300)
        await controller.refresh()
        h.clock.now = localNow.addingTimeInterval(600)
        await controller.refresh()
        #expect(written.value == 0)
        #expect(try h.store.loadSnapshot()?.syncedAt == localNow.addingTimeInterval(600))

        h.clock.now = localNow.addingTimeInterval(1_800)
        await controller.refresh()
        #expect(written.value == 0)

        // Once the time the widget last got is an hour old, one sync reloads it.
        h.clock.now = localNow.addingTimeInterval(3_600)
        await controller.refresh()
        #expect(written.value == 1)
        h.clock.now = localNow.addingTimeInterval(3_900)
        await controller.refresh()
        #expect(written.value == 1)
        #expect(try h.store.loadSnapshot()?.syncedAt == localNow.addingTimeInterval(3_900))
    }

    @Test func contentChangeReloads() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        let controller = h.makeController()
        await controller.restoreSessions()
        let written = Counter()
        controller.onSnapshotWritten = { written.value += 1 }

        h.clock.now = localNow.addingTimeInterval(60)
        await h.api.scriptRepositories("o", .success(.fresh([repoA])))
        await h.api.scriptItems(repoA, .success(.fresh([.fixture(number: 2, createdAt: t2, updatedAt: t2)])))
        await controller.refresh()

        #expect(written.value == 1)
        #expect(try h.store.loadSnapshot()?.repos.first?.newCount == 2)
        // A mark changes what the widget shows, too.
        controller.markSeen(key(2))
        #expect(written.value == 2)
        // Marking it again changes nothing.
        controller.markSeen(key(2))
        #expect(written.value == 2)
    }

    @Test func snapshotKeepsSyncedAtAcrossLaunches() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [record(1, .new)]]))
        let earlier = localNow.addingTimeInterval(-3_600)
        try h.store.saveSnapshot(WidgetSnapshot(status: .ok, logins: ["Me"], reauthLogins: [], syncedAt: earlier, repos: []))
        // Offline: no sync completes, only the session start writes the snapshot.
        await h.api.setOwners(.failure(.network("offline")))
        let controller = h.makeController()

        await controller.restoreSessions()

        #expect(controller.lastSyncAt == nil)
        #expect(try h.store.loadSnapshot()?.syncedAt == earlier)

        // The time of another account is not carried over.
        try h.store.saveSnapshot(WidgetSnapshot(status: .ok, logins: ["someone-else"], reauthLogins: [], syncedAt: earlier, repos: []))
        let other = h.makeController()
        await other.restoreSessions()
        let snapshot = try #require(try h.store.loadSnapshot())
        #expect(snapshot.logins == ["me"])
        #expect(snapshot.syncedAt == nil)
    }

    @Test func failedResetStillEndsSession() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = parent.appending(path: "data", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
            try? FileManager.default.removeItem(at: parent)
        }
        let credentials = ScriptedCredentialStore()
        let api = StubGitHubAPI()
        await api.setOwners(.success([user]))
        let controller = RadarixController(
            store: FileStore(directory: directory), credentials: credentials, makeAPI: { _, _ in api },
            oauthClientID: "client-id", now: { localNow })
        try await controller.addAccount(token: "t", kind: .oauth)
        #expect(controller.auth == .signedIn(login: "me"))
        // The data directory cannot be removed from a read-only parent.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)

        #expect(throws: (any Error).self) { try controller.resetAllData() }

        // The credential is gone, so the session is too.
        #expect(try credentials.load(for: me) == nil)
        #expect(controller.auth == .signedOut)
        #expect(controller.account == nil)
        #expect(controller.credentialKind == nil)
    }

    @Test func signInWhileOfflineWritesSignedInSnapshot() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        await h.api.setOwners(.failure(.network("offline")))
        let controller = h.makeController()

        try await controller.addAccount(token: "t", kind: .oauth)

        #expect(controller.auth == .signedIn(login: "me"))
        let snapshot = try #require(try h.store.loadSnapshot())
        #expect(snapshot.status == .ok)
        #expect(snapshot.logins == ["me"])
    }
}

private let tokenURL = "https://github.com/login/oauth/access_token"
private let renewedAnswer = #"{"access_token":"access-b","refresh_token":"refresh-b","expires_in":28800,"refresh_token_expires_in":15897600}"#

/// A controller on the real client: `oauth` answers the renewals, `github` the API requests.
/// A request without a scripted answer fails like a network error.
@MainActor
private final class RenewalHarness {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let credentials = ScriptedCredentialStore()
    let gate = Gate()
    let clock = TestClock(localNow)
    let oauth = StubTransport()
    let github = StubTransport()
    /// Expired, with a refresh token.
    let expired = Credential(token: "access-a", kind: .oauth, refreshToken: "refresh-a", expiresAt: localNow.addingTimeInterval(-1))
    /// What a renewal at the clock's current time stores.
    var renewed: Credential {
        Credential(
            token: "access-b", kind: .oauth, refreshToken: "refresh-b",
            expiresAt: clock.now.addingTimeInterval(28_800), refreshTokenExpiresAt: clock.now.addingTimeInterval(15_897_600))
    }

    /// Looks valid for hours, but GitHub may reject it.
    let fresh = Credential(token: "access-a", kind: .oauth, refreshToken: "refresh-a", expiresAt: localNow.addingTimeInterval(28_800))

    /// The credential (the expired one by default), its account and settings are on disk.
    /// Renewals wait for `gate`.
    func makeController(_ credential: Credential? = nil) throws -> RadarixController {
        let store = FileStore(directory: directory), github = github, clock = clock
        var settings = AppSettings()
        settings.accountIDs = [me]
        try store.saveSettings(settings)
        try store.saveAccount(account())
        try credentials.save(credential ?? expired, for: me)
        return RadarixController(
            store: store, credentials: credentials,
            makeAPI: { _, tokens in GitHubClient(tokens: tokens, transport: github) },
            oauthClientID: "client-id", oauthTransport: GatedTransport(gate: gate, inner: oauth), now: { clock.now })
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
struct TokenRenewalControllerTests {
    @Test func expiredTokenIsRenewedByAPass() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.gate.open()
        await h.oauth.enqueue(tokenURL, status: 200, body: renewedAnswer)
        let controller = try h.makeController()
        await controller.restoreSessions()
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(try h.credentials.load(for: me) == h.renewed)
        #expect(await h.oauth.sent.count == 1)
        #expect(await h.github.sent.first?.value(forHTTPHeaderField: "Authorization") == "Bearer access-b")
    }

    @Test func removedAccountIsNotSavedByARunningRenewal() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.oauth.enqueue(tokenURL, status: 200, body: renewedAnswer)
        let controller = try h.makeController()
        let pass = Task { await controller.restoreSessions() }
        await h.gate.waitForArrival()
        try controller.removeAccount(me)
        await h.gate.open()
        // The pass waits for the renewal.
        await pass.value
        #expect(await h.oauth.sent.count == 1)
        #expect(try h.credentials.load(for: me) == nil)
    }

    @Test func resetIsNotUndoneByARunningRenewal() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.oauth.enqueue(tokenURL, status: 200, body: renewedAnswer)
        let controller = try h.makeController()
        let pass = Task { await controller.restoreSessions() }
        await h.gate.waitForArrival()
        try controller.resetAllData()
        await h.gate.open()
        await pass.value
        #expect(await h.oauth.sent.count == 1)
        #expect(try h.credentials.load(for: me) == nil)
    }

    @Test func newSignInWinsOverARunningRenewal() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.oauth.enqueue(tokenURL, status: 200, body: renewedAnswer)
        await h.github.enqueue("https://api.github.com/user", status: 200, body: #"{"id":42,"login":"me"}"#)
        let controller = try h.makeController()
        let pass = Task { await controller.restoreSessions() }
        await h.gate.waitForArrival()
        let new = Credential(token: "access-new", kind: .oauth, refreshToken: "refresh-new", expiresAt: localNow.addingTimeInterval(28_800))
        try await controller.addAccount(credential: new)
        await h.gate.open()
        await pass.value
        await controller.pendingRefresh?.value
        #expect(await h.oauth.sent.count == 1)
        #expect(try h.credentials.load(for: me) == new)
        #expect(controller.auth == .signedIn(login: "me"))
    }

    /// Removing failed, so the account is still signed in and its rotated token must be kept.
    @Test func failedRemovalKeepsTheRenewal() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.oauth.enqueue(tokenURL, status: 200, body: renewedAnswer)
        let controller = try h.makeController()
        let pass = Task { await controller.restoreSessions() }
        await h.gate.waitForArrival()
        h.credentials.failDeletes(with: KeychainError(status: -25308), times: 2)
        #expect(throws: KeychainError.self) { try controller.removeAccount(me) }
        #expect(throws: KeychainError.self) { try controller.resetAllData() }
        await h.gate.open()
        await pass.value
        #expect(try h.credentials.load(for: me) == h.renewed)
        #expect(controller.auth == .signedIn(login: "me"))
    }

    @Test func failedSignInKeepsTheRenewal() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.oauth.enqueue(tokenURL, status: 200, body: renewedAnswer)
        await h.github.enqueue("https://api.github.com/user", status: 200, body: #"{"id":42,"login":"me"}"#)
        let controller = try h.makeController()
        let pass = Task { await controller.restoreSessions() }
        await h.gate.waitForArrival()
        h.credentials.failSaves(with: KeychainError(status: -25308), times: 1)
        await #expect(throws: KeychainError.self) { try await controller.addAccount(token: "access-new", kind: .oauth) }
        await h.gate.open()
        await pass.value
        #expect(try h.credentials.load(for: me) == h.renewed)
    }

    @Test func offlineAtExpiryStaysSignedIn() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.gate.open()
        await h.oauth.enqueue(tokenURL, failure: URLError(.notConnectedToInternet))
        let controller = try h.makeController()
        await controller.restoreSessions()
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.syncProblem == .offline)
        #expect(try h.credentials.load(for: me) == h.expired)
        #expect(await h.github.sent.isEmpty)

        // The next pass renews.
        h.clock.now += 30
        await h.oauth.enqueue(tokenURL, status: 200, body: renewedAnswer)
        await controller.refresh()
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(try h.credentials.load(for: me) == h.renewed)
    }

    @Test func rejectedRefreshNeedsReauth() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.gate.open()
        await h.oauth.enqueue(tokenURL, status: 200, body: #"{"error":"bad_refresh_token"}"#)
        let controller = try h.makeController()
        await controller.restoreSessions()
        #expect(controller.auth == .needsReauth(login: "me"))
        #expect(await h.oauth.sent.count == 1)
        #expect(await h.github.sent.isEmpty)
    }

    private static let userURL = "https://api.github.com/user"

    @Test func rejectedFreshTokenWithAServerErrorStaysSignedIn() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.gate.open()
        await h.github.enqueue(Self.userURL, status: 401)
        await h.oauth.enqueue(tokenURL, status: 502)
        let controller = try h.makeController(h.fresh)
        await controller.restoreSessions()
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(await h.github.sent.count == 1)
        #expect(await h.oauth.sent.count == 1)
        #expect(try h.credentials.load(for: me) == h.fresh)
    }

    @Test func rejectedFreshTokenWhileOfflineStaysSignedIn() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.gate.open()
        await h.github.enqueue(Self.userURL, status: 401)
        await h.oauth.enqueue(tokenURL, failure: URLError(.notConnectedToInternet))
        let controller = try h.makeController(h.fresh)
        await controller.restoreSessions()
        #expect(controller.auth == .signedIn(login: "me"))
        #expect(controller.syncProblem == .offline)
        #expect(await h.oauth.sent.count == 1)
        #expect(try h.credentials.load(for: me) == h.fresh)
    }

    @Test func rejectedFreshTokenWithARejectedRefreshNeedsReauth() async throws {
        let h = RenewalHarness()
        defer { h.cleanUp() }
        await h.gate.open()
        // The owners call, then the confirmation.
        await h.github.enqueue(Self.userURL, status: 401)
        await h.github.enqueue(Self.userURL, status: 401)
        await h.oauth.enqueue(tokenURL, status: 200, body: #"{"error":"bad_refresh_token"}"#)
        let controller = try h.makeController(h.fresh)
        await controller.restoreSessions()
        #expect(controller.auth == .needsReauth(login: "me"))
        #expect(await h.github.sent.count == 2)
        #expect(await h.oauth.sent.count == 1)
    }
}

/// Item 1 of repo A, seen at `updatedAt` with all of its `commentCount` comments.
private func seenRecord(
    kind: ItemKind = .issue, isDraft: Bool = false, reviewers: [String] = [], commentCount: Int, updatedAt: Date
) -> ItemRecord {
    ItemRecord(
        item: .fixture(number: 1, kind: kind, isDraft: isDraft, requestedReviewers: reviewers,
                       commentCount: commentCount, createdAt: t0, updatedAt: updatedAt),
        attention: .seen, seenAt: updatedAt, commentsAtSeen: commentCount)
}

@MainActor
struct ItemWriteControllerTests {
    @Test func ownCommentMarksItemSeenAtAnswer() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [seenRecord(kind: .pullRequest, isDraft: true, reviewers: ["carol"], commentCount: 1, updatedAt: t0)]]))
        // `/issues` knows neither drafts nor requested reviewers.
        await h.api.scriptWrite(1, .success(.fixture(number: 1, kind: .pullRequest, title: "Renamed", commentCount: 3, createdAt: t0, updatedAt: t1)))
        let controller = h.makeController()
        await controller.restoreSessions()

        try await controller.postComment("hi", on: key(1))

        #expect(await h.api.calls.contains(.comment("hi", number: 1, repo: repoA.id)))
        let record = try #require(controller.records(in: repoA.id).first { $0.item.key == key(1) })
        #expect(record.attention == .seen)
        #expect(record.seenAt == t1)
        #expect(record.item.updatedAt == t1)
        #expect(record.item.commentCount == 3)
        #expect(record.newComments == 0)
        #expect(record.item.title == "Renamed")
        #expect(record.item.isDraft)
        #expect(record.item.requestedReviewers == ["carol"])
        #expect(controller.writingKeys.isEmpty)
        let stored = try #require(try h.store.loadAccount(me)?.repos[repoA.id]?.records[1])
        #expect(stored.seenAt == t1)
        #expect(stored.newComments == 0)
    }

    @Test func ownCommentDuringSyncSurvivesThePass() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [seenRecord(commentCount: 1, updatedAt: t0)]]))
        await h.api.scriptRepositories("o", .success(.fresh([repoA])), .success(.fresh([repoA])))
        // The pass fetched the item before the comment landed.
        await h.api.scriptItems(
            repoA,
            .success(.fresh([.fixture(number: 1, commentCount: 1, createdAt: t0, updatedAt: t0)])),
            .success(.fresh([.fixture(number: 1, commentCount: 3, createdAt: t0, updatedAt: t1)])))
        await h.api.scriptWrite(1, .success(.fixture(number: 1, commentCount: 3, createdAt: t0, updatedAt: t1)))
        await h.api.holdItems(repoA)
        let controller = h.makeController()

        let restoring = Task { await controller.restoreSessions() }
        await h.api.waitForHeldItems()
        #expect(controller.isSyncing)
        try await controller.postComment("hi", on: key(1))
        await h.api.releaseItems()
        await restoring.value

        #expect(!controller.isSyncing)
        let afterPass = try #require(controller.records(in: repoA.id).first { $0.item.key == key(1) })
        #expect(afterPass.item.updatedAt == t1)
        #expect(afterPass.attention == .seen)
        #expect(afterPass.seenAt == t1)
        #expect(afterPass.newComments == 0)

        // The next pass sees the item at T1, as the user left it.
        await controller.refresh()
        let next = try #require(controller.records(in: repoA.id).first { $0.item.key == key(1) })
        #expect(next.attention == .seen)
        #expect(next.newComments == 0)
        #expect(try h.store.loadAccount(me)?.repos[repoA.id]?.records[1]?.attention == .seen)
    }

    @Test func ownWriteYieldsToNewerRecord() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        var newer = seenRecord(commentCount: 4, updatedAt: t2)
        newer.attention = .updated
        try await h.seed(account([repoA: [newer]]))
        await h.api.scriptWrite(1, .success(.fixture(number: 1, commentCount: 3, createdAt: t0, updatedAt: t1)))
        let controller = h.makeController()
        await controller.restoreSessions()

        try await controller.postComment("hi", on: key(1))

        #expect(controller.records(in: repoA.id).first { $0.item.key == key(1) } == newer)
    }

    @Test func closeUpdatesStatusLocally() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        var open = seenRecord(commentCount: 1, updatedAt: t0)
        open.attention = .updated
        try await h.seed(account([repoA: [open]]))
        await h.api.scriptWrite(1, .success(.fixture(number: 1, status: .closed, commentCount: 1, createdAt: t0, updatedAt: t1)))
        let controller = h.makeController()
        await controller.restoreSessions()

        try await controller.setState(.close(.completed), of: key(1))

        #expect(await h.api.calls.contains(.setState(.close(.completed), number: 1, kind: .issue, repo: repoA.id)))
        let record = try #require(controller.records(in: repoA.id).first { $0.item.key == key(1) })
        #expect(record.item.status == .closed)
        #expect(record.attention == .seen)
        #expect(record.seenAt == t1)
        #expect(try h.store.loadAccount(me)?.repos[repoA.id]?.records[1]?.item.status == .closed)
    }

    @Test func writeWithoutOwnerThrows() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let controller = h.makeController()

        await #expect(throws: ItemWriteError.noOwner) { try await controller.postComment("hi", on: key(1)) }
        await #expect(throws: ItemWriteError.noOwner) { try await controller.setState(.reopen, of: key(1)) }
        #expect(await h.api.calls.isEmpty)
    }

    @Test func secondWriteWhileOneRunsIsDropped() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        try await h.seed(account([repoA: [seenRecord(commentCount: 1, updatedAt: t0)]]))
        await h.api.scriptWrite(1, .success(.fixture(number: 1, commentCount: 2, createdAt: t0, updatedAt: t1)))
        let controller = h.makeController()
        await controller.restoreSessions()
        await h.api.resetCalls()
        await h.api.holdWrite(1)

        let first = Task { try await controller.postComment("hi", on: key(1)) }
        await h.api.waitForHeldWrite()
        #expect(controller.writingKeys == [key(1)])
        try await controller.postComment("again", on: key(1))
        try await controller.setState(.close(nil), of: key(1))
        await h.api.releaseWrite()
        try await first.value

        #expect(await h.api.calls == [.comment("hi", number: 1, repo: repoA.id)])
        #expect(controller.writingKeys.isEmpty)
    }

    @Test func writeThatLandsWithoutAnswerSucceedsWithoutMark() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        var before = seenRecord(commentCount: 1, updatedAt: t0)
        before.attention = .updated
        try await h.seed(account([repoA: [before]]))
        await h.api.scriptWrite(1, .success(nil), .success(nil))
        let controller = h.makeController()
        await controller.restoreSessions()

        try await controller.postComment("hi", on: key(1))
        try await controller.setState(.close(.completed), of: key(1))

        #expect(controller.records(in: repoA.id).first { $0.item.key == key(1) } == before)
        #expect(controller.writingKeys.isEmpty)
        let calls = await h.api.calls
        #expect(calls.contains(.comment("hi", number: 1, repo: repoA.id)))
        #expect(calls.contains(.setState(.close(.completed), number: 1, kind: .issue, repo: repoA.id)))
    }

    @Test func failedWriteLeavesRecordAndClearsWritingKey() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let before = seenRecord(commentCount: 1, updatedAt: t0)
        try await h.seed(account([repoA: [before]]))
        await h.api.scriptWrite(1, .failure(ItemWriteError.refused))
        let controller = h.makeController()
        await controller.restoreSessions()

        await #expect(throws: ItemWriteError.refused) { try await controller.setState(.reopen, of: key(1)) }

        #expect(controller.records(in: repoA.id).first { $0.item.key == key(1) } == before)
        #expect(controller.writingKeys.isEmpty)
    }
}
