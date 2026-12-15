import Foundation
import os

public struct Viewer: Sendable, Equatable {
    public let id: AccountID
    public let login: String
    public init(id: AccountID, login: String) {
        self.id = id
        self.login = login
    }
}

public struct PullDetails: Sendable, Equatable {
    public let isDraft: Bool
    public let requestedReviewers: [String]
    public init(isDraft: Bool, requestedReviewers: [String]) {
        self.isDraft = isDraft
        self.requestedReviewers = requestedReviewers
    }
}

public enum IssueQuery: Sendable, Equatable {
    case openForBaseline
    case changed(since: Date)
}

/// Why assigning or unassigning the viewer did not happen.
public enum AssignError: Error, Equatable, Sendable {
    /// GitHub refused (403, 404) or silently left the assignee out: the sign-in lacks write access.
    case notPermitted
    /// No signed-in account owns the item's repo.
    case noOwner
}

/// Why an issue was closed, as GitHub's `state_reason`.
public enum CloseReason: String, Sendable { case completed, notPlanned = "not_planned" }

/// Closing (with a reason for issues; pull requests ignore it) or reopening an item.
public enum StateChange: Sendable, Equatable { case close(CloseReason?), reopen }

/// Why a comment, close or reopen did not happen.
public enum ItemWriteError: Error, Equatable, Sendable {
    /// GitHub answered 403 or 404: the sign-in may not comment on or change the item.
    case notPermitted
    /// GitHub answered 422, for example a reopen of a pull request whose branch is gone.
    case refused
    /// No signed-in account owns the item's repo.
    case noOwner
}

/// Everything the sync engine needs from GitHub.
public protocol GitHubAPI: Sendable {
    func viewer() async throws -> Viewer
    /// The viewer (user) first, then the organizations they belong to.
    func owners() async throws -> [OwnerRef]
    func repositories(of owner: OwnerRef) async throws -> Fetch<[RepoListing]>
    func items(in repo: RepoRef, query: IssueQuery) async throws -> Fetch<[Item]>
    func openPullDetails(in repo: RepoRef) async throws -> Fetch<[Int: PullDetails]>
    func hasOtherActivity(on item: Item, in repo: RepoRef, since: Date, viewers: ViewerLogins) async throws -> Bool
    /// The item's description rendered to HTML by GitHub; nil when it has none. Never conditional.
    func renderedBody(number: Int, in repo: RepoRef) async throws -> String?
    /// One page of the item's timeline as activity. `page == nil` is the newest page. Never conditional.
    func timelinePage(number: Int, in repo: RepoRef, page: Int?) async throws -> ActivityPage
    /// Assigns (`true`) or unassigns (`false`) `login` on the item and returns the resulting assignee
    /// logins. Throws `AssignError.notPermitted` when GitHub refuses or does not reflect the request.
    func setAssigned(_ assigned: Bool, login: String, number: Int, in repo: RepoRef) async throws -> [String]
    /// Posts a comment, then returns the item as GET /issues/{n} reports it; nil when the comment
    /// landed but that read failed. Throws only when the post itself fails.
    func comment(_ body: String, number: Int, in repo: RepoRef) async throws -> Item?
    /// Issues: PATCH /issues/{n} {state, state_reason}. Pull requests: PATCH /pulls/{n} {state}.
    /// Then returns the item as GET /issues/{n} reports it; nil when the change landed but that read
    /// failed. Throws only when the patch itself fails.
    func setState(_ change: StateChange, number: Int, kind: ItemKind, in repo: RepoRef) async throws -> Item?
    /// Counts, metadata and period activity for one repository, in one GraphQL query plus paging.
    func insights(for repo: RepoRef, since: Date) async throws -> RepoInsights
    func rateLimit() async -> RateLimit?
    /// Forget cached conditional-request state (ETags) for everything under this repo.
    func forgetConditionalState(for repo: RepoRef) async
}

private let writeLog = Logger(subsystem: "dev.noix.radarix", category: "github")

extension GitHubClient: GitHubAPI {
    /// Only page 1 of a paged list is conditional (its ETag stands for the whole list), so every
    /// list is sorted by update time: any change moves the changed entry onto page 1.
    private static let newestFirst = [URLQueryItem(name: "sort", value: "updated"), URLQueryItem(name: "direction", value: "desc")]

    public func viewer() async throws -> Viewer {
        let user: UserDTO = try await get("/user", query: [])
        return Viewer(id: AccountID(rawValue: user.id), login: user.login)
    }

    public func owners() async throws -> [OwnerRef] {
        let me = try await viewer()
        let orgs: [OrgDTO] = try await getAllPages("/user/orgs", query: [])
        return [OwnerRef(login: me.login, kind: .user)] + orgs.map { OwnerRef(login: $0.login, kind: .organization) }
    }

    public func repositories(of owner: OwnerRef) async throws -> Fetch<[RepoListing]> {
        let fetched: Fetch<[RepoDTO]>
        switch owner.kind {
        case .user:
            fetched = try await getAllPagesConditional(
                "/user/repos", query: [URLQueryItem(name: "affiliation", value: "owner")] + Self.newestFirst)
        case .organization:
            fetched = try await getAllPagesConditional(
                "/orgs/\(owner.login)/repos", query: [URLQueryItem(name: "type", value: "all")] + Self.newestFirst)
        }
        switch fetched {
        case .notModified:
            return .notModified
        case .fresh(let repos):
            return .fresh(repos.map {
                RepoListing(
                    ref: RepoRef(id: RepoID(rawValue: $0.id), owner: $0.owner.login, name: $0.name,
                                 isPrivate: $0.private, isArchived: $0.archived, isFork: $0.fork),
                    stats: RepoStats(
                        stars: $0.stargazersCount ?? 0, forks: $0.forksCount ?? 0,
                        openIssuesAndPulls: $0.openIssuesCount ?? 0,
                        pushedAt: $0.pushedAt, description: $0.description, language: $0.language))
            })
        }
    }

    public func items(in repo: RepoRef, query: IssueQuery) async throws -> Fetch<[Item]> {
        var items: [URLQueryItem]
        switch query {
        case .openForBaseline:
            items = [URLQueryItem(name: "state", value: "open")]
        case .changed:
            items = [URLQueryItem(name: "state", value: "all")]
        }
        items += Self.newestFirst
        if case .changed(let since) = query {
            // Fixed format: the URL (and so the ETag cache key) must be identical for the same Date.
            items.append(URLQueryItem(name: "since", value: ISO8601DateFormatter().string(from: since)))
        }
        let path = "/repos/\(repo.owner)/\(repo.name)/issues"
        let fetched: Fetch<[IssueDTO]>
        if case .openForBaseline = query {
            // A baseline must always see the full list, never a 304.
            fetched = .fresh(try await getAllPages(path, query: items))
        } else {
            fetched = try await getAllPagesConditional(path, query: items)
        }
        switch fetched {
        case .notModified: return .notModified
        case .fresh(let issues): return .fresh(issues.map { $0.toItem(repo: repo.id) })
        }
    }

    public func openPullDetails(in repo: RepoRef) async throws -> Fetch<[Int: PullDetails]> {
        let fetched: Fetch<[PullDTO]> = try await getAllPagesConditional(
            "/repos/\(repo.owner)/\(repo.name)/pulls", query: [URLQueryItem(name: "state", value: "open")] + Self.newestFirst)
        switch fetched {
        case .notModified:
            return .notModified
        case .fresh(let pulls):
            var details: [Int: PullDetails] = [:]
            for pull in pulls {
                details[pull.number] = PullDetails(isDraft: pull.draft ?? false,
                                                   requestedReviewers: (pull.requestedReviewers ?? []).map(\.login))
            }
            return .fresh(details)
        }
    }

    public func hasOtherActivity(on item: Item, in repo: RepoRef, since: Date, viewers: ViewerLogins) async throws -> Bool {
        let entries: [TimelineEntryDTO] = try await getLastPage(
            "/repos/\(repo.owner)/\(repo.name)/issues/\(item.key.number)/timeline", query: [])
        return ActivityProbe.hasOtherActivity(
            in: entries, since: since, viewers: viewers,
            itemAuthorIsViewer: viewers.contains(item.author.login))
    }

    public func renderedBody(number: Int, in repo: RepoRef) async throws -> String? {
        struct Rendered: Decodable { let bodyHtml: String? }
        let rendered: Rendered = try await get(
            "/repos/\(repo.owner)/\(repo.name)/issues/\(number)", query: [],
            accept: "application/vnd.github.html+json")
        guard let html = rendered.bodyHtml, !html.isEmpty else { return nil }
        return html
    }

    /// A newest timeline page with fewer raw entries than this is shown together with the page before.
    private static let shortTimelinePage = 20

    /// Pages of up to 100 raw entries with bodies as HTML and as text (`full+json`; `html+json`
    /// would send no `body`). `olderPage` is the `rel="prev"` of the earliest page returned.
    ///
    /// Without `page`, page 1 is fetched and, when it names a `rel="last"`, that page instead. When
    /// that newest page is short, the page before it is added in front, so "Load older" never
    /// opens on a nearly empty page. A commit run across the two pages folds into one entry.
    public func timelinePage(number: Int, in repo: RepoRef, page: Int?) async throws -> ActivityPage {
        let path = "/repos/\(repo.owner)/\(repo.name)/issues/\(number)/timeline"
        func fetch(_ page: Int?) async throws -> (elements: [TimelineItemDTO], links: [String: URL]) {
            try await getPage(
                path, query: page.map { [URLQueryItem(name: "page", value: String($0))] } ?? [],
                accept: "application/vnd.github.full+json")
        }
        let first = try await fetch(page)
        var newest = first
        if page == nil, let last = first.links["last"].map(Self.pageNumber), last > 1 {
            newest = try await fetch(last)
        }
        var items = newest.elements
        var olderPage = newest.links["prev"].map(Self.pageNumber)
        if page == nil, items.count < Self.shortTimelinePage, let previous = olderPage {
            // `first` is page 1 whenever the newest page has a previous one.
            let earlier = try await previous == 1 ? first : fetch(previous)
            items = earlier.elements + items
            olderPage = earlier.links["prev"].map(Self.pageNumber)
        }
        return ActivityPage(entries: ActivityTimeline.entries(from: items, repo: repo), olderPage: olderPage)
    }

    /// The `page` query value of a `Link` URL; GitHub may leave it out of the link to page 1.
    private static func pageNumber(in url: URL) -> Int {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "page" }?.value.flatMap(Int.init) ?? 1
    }

    public func setAssigned(_ assigned: Bool, login: String, number: Int, in repo: RepoRef) async throws -> [String] {
        struct Body: Encodable { let assignees: [String] }
        struct Answer: Decodable {
            struct Assignee: Decodable { let login: String }
            let assignees: [Assignee]?
        }
        let body = try JSONEncoder().encode(Body(assignees: [login]))
        let answer: Answer
        do {
            answer = try await send(
                assigned ? "POST" : "DELETE", "/repos/\(repo.owner)/\(repo.name)/issues/\(number)/assignees", json: body)
        } catch GitHubError.forbidden, GitHubError.notFound {
            throw AssignError.notPermitted
        }
        let logins = (answer.assignees ?? []).map(\.login)
        let contains = logins.contains { $0.caseInsensitiveCompare(login) == .orderedSame }
        guard contains == assigned else { throw AssignError.notPermitted }
        return logins
    }

    /// Throws `ItemWriteError.notPermitted` for a 403 or 404 on the post and `.refused` for a 422.
    public func comment(_ body: String, number: Int, in repo: RepoRef) async throws -> Item? {
        struct Body: Encodable { let body: String }
        try await write("POST", "/repos/\(repo.owner)/\(repo.name)/issues/\(number)/comments", Body(body: body))
        return await itemAfterWrite(number: number, in: repo)
    }

    /// Throws `ItemWriteError.notPermitted` for a 403 or 404 on the patch and `.refused` for a 422.
    public func setState(_ change: StateChange, number: Int, kind: ItemKind, in repo: RepoRef) async throws -> Item? {
        struct Body: Encodable {
            let state: String
            /// Left out when nil; only issues send one.
            let stateReason: String?
            enum CodingKeys: String, CodingKey { case state, stateReason = "state_reason" }
        }
        let body: Body
        switch change {
        case .close(let reason): body = Body(state: "closed", stateReason: kind == .issue ? reason?.rawValue : nil)
        case .reopen: body = Body(state: "open", stateReason: nil)
        }
        let collection = kind == .issue ? "issues" : "pulls"
        try await write("PATCH", "/repos/\(repo.owner)/\(repo.name)/\(collection)/\(number)", body)
        return await itemAfterWrite(number: number, in: repo)
    }

    /// Sends a write whose answer is not needed. A 403 or 404 becomes `ItemWriteError.notPermitted`,
    /// a 422 `.refused`; every other error passes through.
    private func write(_ method: String, _ path: String, _ body: any Encodable) async throws {
        struct Ignored: Decodable {}
        do {
            let _: Ignored = try await send(method, path, json: try JSONEncoder().encode(body))
        } catch GitHubError.forbidden, GitHubError.notFound {
            throw ItemWriteError.notPermitted
        } catch GitHubError.http(422) {
            throw ItemWriteError.refused
        }
    }

    /// The item as `GET /issues/{n}` reports it after a write that landed; pull requests come without
    /// draft and reviewers. Nil when the read fails: the write is done, so the error must not make it
    /// look failed (a retry would repeat it).
    private func itemAfterWrite(number: Int, in repo: RepoRef) async -> Item? {
        let path = "/repos/\(repo.owner)/\(repo.name)/issues/\(number)"
        do {
            let issue: IssueDTO = try await get(path, query: [])
            return issue.toItem(repo: repo.id)
        } catch {
            // The path and the error only: never the request body or a token.
            writeLog.notice("Reading \(path, privacy: .public) back after a write failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    public func rateLimit() async -> RateLimit? { latestRateLimit }
}
