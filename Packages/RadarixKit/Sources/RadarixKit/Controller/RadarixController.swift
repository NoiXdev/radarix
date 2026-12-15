import Foundation
import Observation
import os

public enum AuthState: Sendable, Equatable {
    case signedOut, signedIn(login: String), needsReauth(login: String)
}

/// Why the last sync attempt could not run fully. Repo failures are in `SyncReport.repoFailures`.
public enum SyncProblem: Sendable, Equatable {
    /// GitHub could not be reached; stored data is shown.
    case offline
    /// No sync before this time.
    case rateLimited(until: Date)
}

/// Why an item's description could not be fetched.
public enum DescriptionError: Error { case noOwner }

/// Why a repository's insights could not be fetched.
public enum InsightsError: Error { case noOwner }

/// The app's single source of truth: settings, one session per signed-in account, repo ownership,
/// scheduling and the widget snapshot.
///
/// Every repo is synced by one account, its owner: the earliest account in `settings.accountIDs`
/// whose watch configuration includes it, computed from each account's persisted repo lists so an
/// unhealthy account keeps its repos.
@MainActor @Observable
public final class RadarixController {
    public private(set) var settings: AppSettings
    /// One per account in `settings.accountIDs` that could be restored or was added, in that order.
    /// An account restored without a usable credential has a session in needs-reauth.
    public private(set) var sessions: [AccountSession] = []
    /// Repo id to owning account, from the last sync pass or, before it, from the restore.
    public private(set) var ownership: [RepoID: AccountID] = [:]
    /// Called after every sync of a session that completed, with that session's account.
    @ObservationIgnored public var onSyncReport: ((AccountData, SyncReport) -> Void)?
    /// Called when the widget should reload: the snapshot was removed, or what it shows changed,
    /// or its `syncedAt` moved `snapshotReloadAge` past the one of the last call.
    @ObservationIgnored public var onSnapshotWritten: (() -> Void)?

    /// A sync time this much newer than the widget's is worth a reload: half of
    /// `WidgetSnapshot.staleAfter`, so a widget of a syncing app never shows its data as stale.
    public static let snapshotReloadAge: TimeInterval = WidgetSnapshot.staleAfter / 2

    /// The refresh started by the last watch change.
    @ObservationIgnored var pendingRefresh: Task<Void, Never>?

    private let store: FileStore
    private let credentials: CredentialStore
    private let makeAPI: @Sendable (Credential, any TokenSource) -> GitHubAPI
    private let oauthClientID: String
    let oauthTransport: HTTPTransport
    private let now: @Sendable () -> Date

    /// The renewer of every OAuth account. Invalidate it in the same step, without a suspension
    /// point, as the keychain call that replaces or deletes its credential.
    @ObservationIgnored private var renewers: [AccountID: TokenRenewer] = [:]
    /// Accounts in needs-reauth because the keychain could not read their credential for now.
    /// `refresh()` loads it again.
    @ObservationIgnored private var unreadableCredentials: Set<AccountID> = []
    /// A sync pass is running.
    @ObservationIgnored private var passRunning = false
    /// A watch change arrived after the running sync took its snapshot.
    @ObservationIgnored private var followUpRefresh = false
    /// `pendingRefresh` was started but has not begun its refresh yet.
    @ObservationIgnored private var refreshQueued = false
    /// A `refresh(repo:)` is syncing its repo.
    @ObservationIgnored private var repoRefreshRunning = false
    /// Waiting for the running pass or repo refresh to end.
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// How many passes started their item phase.
    @ObservationIgnored private var itemPhases = 0
    /// Repo id to the last item phase that synced it completely.
    @ObservationIgnored private var syncedInPhase: [RepoID: Int] = [:]
    @ObservationIgnored private var scheduler: Task<Void, Never>?
    @ObservationIgnored private var schedulerEnabled = false
    /// The snapshot last saved by this controller; nil before the first write and after a reset.
    @ObservationIgnored private var writtenSnapshot: WidgetSnapshot?
    /// The `syncedAt` of the snapshot at the last `onSnapshotWritten` call.
    @ObservationIgnored private var reloadedSyncedAt: Date?
    /// The previous launch's sync time, from the snapshot file, for the accounts it names.
    @ObservationIgnored private var carriedSyncedAt: (logins: Set<String>, date: Date)?
    /// `markAllSeen` is saving; it writes the snapshot once itself.
    @ObservationIgnored private var suppressSnapshot = false

    private static let log = Logger(subsystem: "dev.noix.radarix", category: "controller")

    public init(
        store: FileStore, credentials: CredentialStore, makeAPI: @escaping @Sendable (Credential, any TokenSource) -> GitHubAPI,
        oauthClientID: String, oauthTransport: HTTPTransport = URLSessionTransport(followsRedirects: false), now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.store = store
        self.credentials = credentials
        self.makeAPI = makeAPI
        self.oauthClientID = oauthClientID
        self.oauthTransport = oauthTransport
        self.now = now
        // A corrupt settings file falls back to defaults (known v1 limitation).
        settings = (try? store.loadSettings()) ?? AppSettings()
    }

    // MARK: Workspace state

    public var isSignedIn: Bool { !sessions.isEmpty }
    public var isSyncing: Bool { sessions.contains { $0.isSyncing } }
    public var needsReauth: [AccountSession] { sessions.filter { $0.auth == .needsReauth } }
    /// The logins of every account: who counts as "me".
    public var viewers: ViewerLogins { ViewerLogins(sessions.map(\.login)) }

    /// The oldest `lastSyncAt` of the sessions that do not need reauth, or of all when every one
    /// does; nil without sessions or when one of those never completed a sync.
    public var lastSyncAt: Date? {
        let healthy = sessions.filter { $0.auth == .ok }
        let considered = healthy.isEmpty ? sessions : healthy
        guard !considered.isEmpty else { return nil }
        var oldest: Date?
        for session in considered {
            guard let date = session.lastSyncAt else { return nil }
            oldest = min(oldest ?? date, date)
        }
        return oldest
    }

    public func session(for id: AccountID) -> AccountSession? {
        sessions.first { $0.accountID == id }
    }

    /// The session whose state of `repo` is shown and marked: its owner, or for a repo without
    /// one (not yet computed, or a state kept for an owner whose repo list is unknown) the first
    /// session that has a state of it.
    ///
    /// The fallback exists for those kept unknown-owner states: without it, a single account could
    /// not mark a repo whose owner's list it failed to fetch. So the spec's "a mark on a repo that
    /// no session owns is dropped" applies to repos that no session owns or holds a state of.
    public func owner(of repo: RepoID) -> AccountSession? {
        if let id = ownership[repo] { return session(for: id) }
        return sessions.first { $0.account.repos[repo] != nil }
    }

    /// The listing stats of `id`, from the account that owns it.
    public func repoStats(_ id: RepoID) -> RepoStats? {
        owner(of: id)?.account.stats[id]
    }

    /// The state of every repo, each from its owner.
    public var repos: [RepoID: RepoState] {
        var result: [RepoID: RepoState] = [:]
        for session in sessions {
            for (id, state) in session.account.repos where result[id] == nil && owner(of: id) === session {
                result[id] = state
            }
        }
        return result
    }

    // MARK: Accounts

    /// Builds a session for every account in `settings.accountIDs`, assigns repo ownership from
    /// the stored repo lists, writes the snapshot, then syncs. Stored data is shown even when
    /// offline.
    ///
    /// An account whose credential is missing or cannot be read is restored from its account file
    /// in needs-reauth: it keeps its place, its repos and its login as "me", and never syncs until
    /// it signs in again. An account that has neither a usable credential nor a readable file stays
    /// in `settings.accountIDs` without a session.
    public func restoreSessions() async {
        for id in settings.accountIDs where session(for: id) == nil {
            let credential: Credential?
            var loadSucceeded = true
            do {
                credential = try credentials.load(for: id)
            } catch {
                Self.log.error("Loading the credential of account \(id.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                if (error as? KeychainError)?.isTemporary == true { unreadableCredentials.insert(id) }
                credential = nil
                loadSucceeded = false
            }
            let stored = try? store.loadAccount(id)
            guard let credential else {
                // A load error is logged above; this is the item not being there at all.
                if loadSucceeded { Self.log.error("Account \(id.rawValue, privacy: .public) has no credential") }
                if let stored { insert(configured(AccountSession(withoutCredential: stored, store: store, now: now))) }
                continue
            }
            if let stored {
                insert(makeSession(account: stored, credential: credential))
                continue
            }
            let api = connect(id, credential: credential)
            // No (readable) account file: sign in with the stored credential; on failure skip it.
            do {
                let viewer = try await api.viewer()
                guard viewer.id == id else {
                    // Without a file there is nothing to show for it either.
                    Self.log.error("The credential of account \(id.rawValue) belongs to another account")
                    continue
                }
                let account = try loadOrCreateAccount(viewer, existing: nil)
                guard session(for: id) == nil else { continue }
                insert(makeSession(account: account, credential: credential, api: api))
            } catch {
                Self.log.error("Restoring account \(id.rawValue) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        // The UI and the snapshot follow the ownership rule before the first pass.
        ownership = RepoOwnership.assign(sessions.map { ($0.accountID, $0.watchedRepos()) })
        writeSnapshot()
        // The credentials were just tried; the retry starts with the next refresh.
        await runRefresh()
    }

    /// Validates the token, keeps any stored data of that account, saves the credential, then syncs.
    /// A new account goes to the end of the list; one already in it gets the new credential.
    ///
    /// An account already in the list gets a new session. That session takes over the old one's owners, last sync, last report, rate limit
    /// and unknown owners, so nothing resets and the snapshot's sync time does not go back.
    ///
    /// Returns which account the token belongs to, and whether it was not in the list before. A
    /// sign-in meant to add another account can land on one already in it when github.com is
    /// signed in to that one; the caller tells the user instead of closing silently.
    @discardableResult
    public func addAccount(token: String, kind: CredentialKind) async throws -> AddedAccount {
        try await addAccount(credential: Credential(token: token, kind: kind))
    }

    /// Adds the account the credential belongs to, keeping its refresh token and expiry.
    @discardableResult
    public func addAccount(credential: Credential) async throws -> AddedAccount {
        let kind = credential.kind
        // Only the new session may renew the credential, once it is saved.
        let viewer = try await makeAPI(credential, StaticTokenSource(credential.token)).viewer()
        let previous = session(for: viewer.id)
        let renewsSignIn = previous?.auth == .needsReauth
        let added = AddedAccount(
            accountID: viewer.id, login: viewer.login, isNew: !settings.accountIDs.contains(viewer.id),
            renewsSignIn: renewsSignIn)
        let account = try loadOrCreateAccount(viewer, existing: previous)
        try credentials.save(credential, for: viewer.id)
        dropRenewer(of: viewer.id)
        let outcome = added.isNew ? "new" : renewsSignIn ? "renewed" : "already signed in"
        Self.log.notice("Saved a \(kind.rawValue, privacy: .public) credential for account \(viewer.id.rawValue, privacy: .public) (\(outcome, privacy: .public))")
        let expiry = credential.expiresAt?.formatted(.iso8601) ?? "never"
        Self.log.notice("The credential of account \(viewer.id.rawValue, privacy: .public) expires: \(expiry, privacy: .public), can be renewed: \(credential.refreshToken != nil, privacy: .public)")
        unreadableCredentials.remove(viewer.id)
        if !settings.accountIDs.contains(viewer.id) { settings.accountIDs.append(viewer.id) }
        let session = makeSession(account: account, credential: credential)
        if let previous { session.adopt(from: previous) }
        insert(session)
        saveSettings()
        if passRunning {
            // The running pass started without this session.
            requestRefresh()
        } else {
            await refresh()
        }
        return added
    }

    private var deviceFlow: DeviceFlow { DeviceFlow(clientID: oauthClientID, transport: oauthTransport, now: now) }

    public func startDeviceFlow() async throws -> DeviceCode {
        try await deviceFlow.start()
    }

    /// Waits until GitHub accepts the sign-in, then adds the account. `onAccepted` runs once GitHub
    /// handed out the token, before the account is added and syncs.
    @discardableResult
    public func completeDeviceFlow(_ code: DeviceCode, onAccepted: () -> Void = {}) async throws -> AddedAccount {
        let token = try await deviceFlow.waitForToken(code)
        onAccepted()
        return try await addAccount(credential: token.credential)
    }

    /// Deletes the account's credential and drops it from the list; its account file stays, so
    /// adding it again resumes its settings and seen state. Another account may take over its repos.
    public func removeAccount(_ id: AccountID) throws {
        try credentials.delete(for: id)
        dropRenewer(of: id)
        Self.log.notice("Deleted the credential of account \(id.rawValue, privacy: .public)")
        unreadableCredentials.remove(id)
        if let index = sessions.firstIndex(where: { $0.accountID == id }) {
            sessions[index].end()
            sessions.remove(at: index)
        }
        // Marks on its repos are dropped until the next pass assigns them.
        ownership = ownership.filter { $0.value != id }
        settings.accountIDs.removeAll { $0 == id }
        if sessions.isEmpty { stopWork() }
        saveSettings()
        if !sessions.isEmpty { requestRefresh() }
    }

    /// Deletes every credential and every file, the widget snapshot included.
    public func resetAllData() throws {
        // When this throws, the renewers stay valid: the sessions go on, and a rotated token must be
        // kept. A running renewal may then store again a credential that was already deleted.
        try credentials.deleteAll()
        for id in renewers.keys { dropRenewer(of: id) }
        Self.log.notice("Deleted every credential")
        unreadableCredentials = []
        do {
            try store.resetAll()
        } catch {
            // Without credentials the sessions cannot go on, whatever files are left.
            endAll()
            writeSnapshot()
            throw error
        }
        endAll()
        settings = AppSettings()
        writtenSnapshot = nil
        reloadedSyncedAt = nil
        // No snapshot is written after the wipe; the widget reloads into its signed-out state.
        onSnapshotWritten?()
    }

    /// The stored account of `viewer` (or the running session's, which is at least as new), with
    /// the current login, saved; a new one when there is none.
    private func loadOrCreateAccount(_ viewer: Viewer, existing: AccountSession?) throws -> AccountData {
        var account = try existing?.account ?? store.loadAccount(viewer.id)
            ?? AccountData(accountID: viewer.id, login: viewer.login)
        account.login = viewer.login
        try store.saveAccount(account)
        return account
    }

    /// A session for an account with its credential. `api` is the one `connect` already made for it, if any.
    private func makeSession(account: AccountData, credential: Credential, api: GitHubAPI? = nil) -> AccountSession {
        let api = api ?? connect(account.accountID, credential: credential)
        return configured(AccountSession(account: account, credential: credential, api: api, store: store, now: now))
    }

    /// The API for a credential in the keychain. An OAuth credential gets a renewer, which takes
    /// the place of the account's last one.
    private func connect(_ id: AccountID, credential: Credential) -> GitHubAPI {
        dropRenewer(of: id)
        guard credential.kind == .oauth else { return makeAPI(credential, StaticTokenSource(credential.token)) }
        let flow = deviceFlow
        let renewer = TokenRenewer(
            account: id, credential: credential, store: credentials, refresh: { try await flow.refresh($0) }, now: now)
        renewers[id] = renewer
        return makeAPI(credential, renewer)
    }

    private func dropRenewer(of id: AccountID) {
        renewers.removeValue(forKey: id)?.invalidate()
    }

    private func configured(_ session: AccountSession) -> AccountSession {
        session.onSaved = { [weak self] in self?.accountSaved() }
        session.onWatchChanged = { [weak self] in self?.requestRefresh() }
        return session
    }

    /// Puts `session` in its place by `settings.accountIDs`, ending a session of the same account.
    private func insert(_ session: AccountSession) {
        let wasEmpty = sessions.isEmpty
        if let index = sessions.firstIndex(where: { $0.accountID == session.accountID }) {
            sessions[index].end()
            sessions[index] = session
        } else {
            let order = settings.accountIDs
            let rank = { (id: AccountID) in order.firstIndex(of: id) ?? order.count }
            let index = sessions.firstIndex { rank($0.accountID) > rank(session.accountID) } ?? sessions.endIndex
            sessions.insert(session, at: index)
        }
        guard wasEmpty else { return }
        // The widget keeps showing how old its data is, also after a relaunch.
        carriedSyncedAt = (try? store.loadSnapshot()).flatMap { previous in
            guard let date = previous.syncedAt, !previous.logins.isEmpty else { return nil }
            return (Set(previous.logins.map { $0.lowercased() }), date)
        }
        if schedulerEnabled { launchScheduler() }
    }

    private func endAll() {
        for session in sessions { session.end() }
        sessions = []
        ownership = [:]
        stopWork()
    }

    /// Without sessions nothing is scheduled.
    private func stopWork() {
        scheduler?.cancel()
        scheduler = nil
        pendingRefresh?.cancel()
        pendingRefresh = nil
        refreshQueued = false
        followUpRefresh = false
        carriedSyncedAt = nil
    }

    // MARK: Sync

    /// Syncs every account once. Does nothing while syncing or when signed out; an account that
    /// needs reauth or waits for a rate limit to reset skips the pass. A running `refresh(repo:)`
    /// finishes first.
    public func refresh() async {
        await runRefresh(retryingCredentials: true)
    }

    private func runRefresh(retryingCredentials: Bool = false) async {
        while repoRefreshRunning, !passRunning { await waitForIdle() }
        guard !passRunning, !sessions.isEmpty else { return }
        if retryingCredentials { retryUnreadableCredentials() }
        passRunning = true
        let completed = await runPass()
        passRunning = false
        // Saves during the pass were left for this one write.
        writeSnapshot()
        if followUpRefresh || (!completed && !sessions.isEmpty) {
            followUpRefresh = false
            requestRefresh()
        }
        resumeIdleWaiters()
    }

    /// Loads again the credentials the keychain could not read. An account that has one now gets
    /// a full session in place of its needs-reauth one, unless it signed in meanwhile. Runs
    /// without a suspension point, so a pass starts with the result.
    private func retryUnreadableCredentials() {
        for id in unreadableCredentials {
            let credential: Credential?
            do {
                credential = try credentials.load(for: id)
            } catch {
                if (error as? KeychainError)?.isTemporary == true { continue }
                Self.log.error("Loading the credential of account \(id.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                unreadableCredentials.remove(id)
                continue
            }
            unreadableCredentials.remove(id)
            guard let credential, let old = session(for: id), old.credentialKind == nil else { continue }
            let session = makeSession(account: old.account, credential: credential)
            session.adopt(from: old)
            insert(session)
        }
    }

    /// Repos with a `refresh(repo:)` waiting or running.
    public private(set) var refreshingRepos: Set<RepoID> = []

    /// Syncs one repo with its owning session, through the engine code of a pass, and reports it
    /// to `onSyncReport` like a pass. Every other repo's state stays as it is.
    ///
    /// It never runs alongside a pass: while one runs, it waits for it, then skips when that pass
    /// synced the repo after this request came in. A request for a repo already in
    /// `refreshingRepos` returns at once. A repo without an owner, and an owner that needs reauth
    /// or waits for a rate limit to reset, skip it.
    public func refresh(repo id: RepoID) async {
        guard !sessions.isEmpty, refreshingRepos.insert(id).inserted else { return }
        defer { refreshingRepos.remove(id) }
        // A pass whose item phase starts from here on syncs the repo after this request.
        let laterPhase = itemPhases + 1
        while passRunning || repoRefreshRunning { await waitForIdle() }
        if let phase = syncedInPhase[id], phase >= laterPhase { return }
        guard let accountID = ownership[id], let session = session(for: accountID),
            let repo = session.watchedRepos().first(where: { $0.id == id })
        else { return }

        repoRefreshRunning = true
        let report = await session.syncRepo(repo, viewers: viewers)
        repoRefreshRunning = false
        writeSnapshot()
        if let report, isCurrent(session) { onSyncReport?(session.account, report) }
        resumeIdleWaiters()
    }

    private func waitForIdle() async {
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Each waiter checks again what it waits for.
    private func resumeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Repeats `refresh()` every `settings.refreshInterval` while signed in.
    public func startScheduler() {
        schedulerEnabled = true
        if scheduler == nil, !sessions.isEmpty { launchScheduler() }
    }

    private func launchScheduler() {
        scheduler?.cancel()
        scheduler = Task { [weak self] in
            while let interval = self?.settings.refreshInterval {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                await self?.refresh()
            }
        }
    }

    /// Starts a refresh now, or right after the running one.
    private func requestRefresh() {
        if passRunning || refreshQueued {
            followUpRefresh = true
            return
        }
        refreshQueued = true
        pendingRefresh = Task {
            refreshQueued = false
            await refresh()
        }
    }

    /// Resolves every session in account order, assigns repo ownership, then syncs the items of
    /// every resolved session concurrently. Returns false when a session ended meanwhile and its
    /// result was discarded.
    private func runPass() async -> Bool {
        // The pass reads the watch config from here on.
        followUpRefresh = false
        let pass = sessions
        var resolved: [AccountSession] = []
        for session in pass where isCurrent(session) {
            if await session.resolve() { resolved.append(session) }
        }

        // Sessions that could not resolve keep their repos through their persisted lists.
        ownership = RepoOwnership.assign(sessions.map { ($0.accountID, $0.watchedRepos()) })
        let viewers = viewers
        let jobs = resolved.filter(isCurrent).map { session in
            let id = session.accountID
            let owned = session.watchedRepos().filter { ownership[$0.id] == id }
            let keep = RepoResolver.stored(in: session.account, ownedBy: session.unknownOwners)
                .filter { ownership[$0] == nil || ownership[$0] == id }
            return (session: session, owned: owned, keep: keep)
        }
        itemPhases += 1
        let phase = itemPhases
        // Each resolved session must run its item phase, also when it owns nothing: that drops
        // the states of repos another account owns and ends its pass.
        let results = await withTaskGroup(of: (Int, SyncReport?).self) { group in
            for (index, job) in jobs.enumerated() {
                group.addTask {
                    (index, await job.session.syncItems(owned: job.owned, keep: job.keep, viewers: viewers))
                }
            }
            var results = [SyncReport?](repeating: nil, count: jobs.count)
            for await (index, report) in group { results[index] = report }
            return results
        }
        var synced: [ObjectIdentifier: SyncReport] = [:]
        for (job, report) in zip(jobs, results) {
            guard let report else { continue }
            synced[ObjectIdentifier(job.session)] = report
            // A stop leaves unknown which repos were synced.
            guard report.isComplete else { continue }
            for repo in job.owned where report.repoFailures[repo.id] == nil { syncedInPhase[repo.id] = phase }
        }

        var completed = true
        for session in pass {
            guard isCurrent(session) else {
                completed = false
                continue
            }
            if resolved.contains(where: { $0 === session }) {
                guard let report = synced[ObjectIdentifier(session)] else {
                    completed = false
                    continue
                }
                onSyncReport?(session.account, report)
            } else if let stopped = session.stoppedReport {
                onSyncReport?(session.account, stopped)
            }
        }
        return completed
    }

    private func isCurrent(_ session: AccountSession) -> Bool {
        sessions.contains { $0 === session }
    }

    // MARK: Settings and watch config

    public func updateSettings(_ change: (inout AppSettings) -> Void) {
        let interval = settings.refreshInterval
        change(&settings)
        saveSettings()
        if settings.refreshInterval != interval, scheduler != nil { launchScheduler() }
    }

    public func setOwnerMode(_ mode: OwnerMode, for owner: String, in account: AccountID) {
        session(for: account)?.setOwnerMode(mode, for: owner)
    }

    public func setNotifications(_ on: Bool, for repo: RepoID, in account: AccountID) {
        session(for: account)?.setNotifications(on, for: repo)
    }

    public func setShowArchived(_ on: Bool, in account: AccountID) {
        session(for: account)?.setShowArchived(on)
    }

    // MARK: Marks

    /// Goes to the repo's owner; dropped when it has none.
    public func markSeen(_ key: ItemKey) {
        owner(of: key.repo)?.markSeen(key)
        writeSnapshot()
    }

    public func markUnseen(_ key: ItemKey) {
        owner(of: key.repo)?.markUnseen(key)
        writeSnapshot()
    }

    public func markRepoSeen(_ repo: RepoID) {
        owner(of: repo)?.markRepoSeen(repo)
        writeSnapshot()
    }

    public func markAllSeen() {
        suppressSnapshot = true
        for session in sessions { session.markAllSeen() }
        suppressSnapshot = false
        writeSnapshot()
    }

    /// Items with an assign or unassign request in flight. A second request for one of them is
    /// dropped, so two overlapping writes cannot leave a stale assignee list.
    public private(set) var assigningKeys: Set<ItemKey> = []

    /// Assigns or unassigns the owning account's login on GitHub, then stores the resulting
    /// assignees. Attention is unchanged. Throws `AssignError.noOwner` when no session owns the repo.
    /// Returns at once, without a request, while the item is in `assigningKeys`.
    public func setAssigned(_ assigned: Bool, key: ItemKey) async throws {
        guard let session = owner(of: key.repo), let repo = repos[key.repo]?.repo else {
            throw AssignError.noOwner
        }
        guard assigningKeys.insert(key).inserted else { return }
        defer { assigningKeys.remove(key) }
        let logins = try await session.setAssigned(assigned, number: key.number, in: repo)
        session.setAssignees(logins, for: key)
        writeSnapshot()
    }

    /// Items with a comment, close or reopen in flight. A second write for one of them is dropped,
    /// so one click cannot post twice and two writes cannot race their answers.
    public private(set) var writingKeys: Set<ItemKey> = []

    /// Comments on the item with the owning account, then marks it seen as of GitHub's answer; when
    /// the item cannot be read back, the comment still counts as posted and nothing is marked.
    /// Throws `ItemWriteError.noOwner` when no session owns the repo or holds the item. Returns at
    /// once, without a request, while the item is in `writingKeys`.
    public func postComment(_ body: String, on key: ItemKey) async throws {
        try await write(key) { session, repo, _ in
            try await session.comment(body, number: key.number, in: repo)
        }
    }

    /// Closes or reopens the item with the owning account, then stores its status and marks it seen
    /// as of GitHub's answer; when the item cannot be read back, the change still counts as done
    /// and the record stays until the next sync. Throws `ItemWriteError.noOwner` when no session
    /// owns the repo or holds the item. Returns at once, without a request, while the item is in
    /// `writingKeys`.
    public func setState(_ change: StateChange, of key: ItemKey) async throws {
        try await write(key) { session, repo, kind in
            try await session.setState(change, number: key.number, kind: kind, in: repo)
        }
    }

    /// Runs one own write through the owner of `key`'s repo and records GitHub's answer, if any.
    private func write(
        _ key: ItemKey, _ send: (AccountSession, RepoRef, ItemKind) async throws -> Item?
    ) async throws {
        guard let session = owner(of: key.repo), let state = repos[key.repo],
              let kind = state.records[key.number]?.item.kind else {
            throw ItemWriteError.noOwner
        }
        guard writingKeys.insert(key).inserted else { return }
        defer { writingKeys.remove(key) }
        guard let item = try await send(session, state.repo, kind) else { return }
        session.recordOwnWrite(item)
        writeSnapshot()
    }

    /// Whether the owning account's login is among the item's assignees; nil without an owner.
    public func isAssignedToOwner(_ key: ItemKey) -> Bool? {
        guard let session = owner(of: key.repo) else { return nil }
        let assignees = session.account.repos[key.repo]?.records[key.number]?.item.assignees ?? []
        return assignees.contains { $0.caseInsensitiveCompare(session.login) == .orderedSame }
    }

    // MARK: Queries

    /// The item's description as HTML, fetched with the owning account's credential.
    /// Throws `DescriptionError.noOwner` when no session owns the repo or it has no state.
    public func renderedDescription(of key: ItemKey) async throws -> String? {
        guard let session = owner(of: key.repo), let repo = repos[key.repo]?.repo else {
            throw DescriptionError.noOwner
        }
        return try await session.renderedBody(number: key.number, in: repo)
    }

    /// One page of the item's activity (nil: the newest), fetched with the owning account's
    /// credential. Throws `DescriptionError.noOwner` when no session owns the repo or it has no
    /// state.
    public func activity(of key: ItemKey, page: Int?) async throws -> ActivityPage {
        guard let session = owner(of: key.repo), let repo = repos[key.repo]?.repo else {
            throw DescriptionError.noOwner
        }
        return try await session.timelinePage(number: key.number, in: repo, page: page)
    }

    /// Counts and facts of a repo over the last `days` days, fetched with the owning account's credential.
    /// Throws `InsightsError.noOwner` when no session owns the repo or it is not watched.
    public func insights(for id: RepoID, days: Int) async throws -> RepoInsights {
        guard let session = owner(of: id),
            let repo = repos[id]?.repo ?? session.watchedRepos().first(where: { $0.id == id })
        else { throw InsightsError.noOwner }
        return try await session.insights(for: repo, since: now().addingTimeInterval(-Double(days) * 86_400))
    }

    /// Records of one repo, or of every watched repo for nil, each repo from its owner.
    /// Unfiltered and unsorted.
    public func records(in repo: RepoID?) -> [ItemRecord] {
        if let repo { return owner(of: repo)?.account.repos[repo].map { Array($0.records.values) } ?? [] }
        return repos.values.flatMap { $0.records.values }
    }

    public func counts(in repo: RepoID?) -> AttentionCounts {
        ItemFilter.counts(records(in: repo), bots: settings.botDisplay)
    }

    public func kindCounts(in repo: RepoID?) -> KindCounts {
        ItemFilter.kindCounts(records(in: repo), bots: settings.botDisplay)
    }

    // MARK: Persistence

    private func saveSettings() {
        do {
            try store.saveSettings(settings)
        } catch {
            Self.log.error("Saving the settings failed: \(error.localizedDescription, privacy: .public)")
        }
        writeSnapshot()
    }

    /// Account saves during a pass are written once at its end.
    private func accountSaved() {
        if !passRunning, !suppressSnapshot { writeSnapshot() }
    }

    /// The widget's view of every session at once: `.signedOut` without one. Saved when it differs
    /// from the last one; the widget reloads only when `needsReload` says so, to stay within its budget.
    private func writeSnapshot() {
        let logins = sessions.map(\.login)
        let snapshot = WidgetSnapshot.make(
            repos: Array(repos.values), logins: logins, reauthLogins: needsReauth.map(\.login), settings: settings,
            viewers: viewers, syncedAt: lastSyncAt ?? carriedSyncedAt(for: logins))
        guard snapshot != writtenSnapshot else { return }
        do {
            try store.saveSnapshot(snapshot)
        } catch {
            Self.log.error("Saving the widget snapshot failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        let previous = writtenSnapshot
        writtenSnapshot = snapshot
        guard Self.needsReload(snapshot, previous: previous, reloadedSyncedAt: reloadedSyncedAt) else { return }
        reloadedSyncedAt = snapshot.syncedAt
        onSnapshotWritten?()
    }

    /// Only when the previous snapshot named the same accounts, ignoring case and order.
    private func carriedSyncedAt(for logins: [String]) -> Date? {
        guard let carried = carriedSyncedAt, carried.logins == Set(logins.map { $0.lowercased() }) else { return nil }
        return carried.date
    }

    /// True for the first write, for changed content, and for a `syncedAt` that appeared, went away
    /// or is `snapshotReloadAge` newer than the widget's.
    private static func needsReload(_ snapshot: WidgetSnapshot, previous: WidgetSnapshot?, reloadedSyncedAt: Date?) -> Bool {
        guard let previous else { return true }
        var sameTime = snapshot
        sameTime.syncedAt = previous.syncedAt
        if sameTime != previous { return true }
        switch (snapshot.syncedAt, reloadedSyncedAt) {
        case (nil, nil): return false
        case (let syncedAt?, let reloaded?): return syncedAt.timeIntervalSince(reloaded) >= snapshotReloadAge
        default: return true
        }
    }
}
