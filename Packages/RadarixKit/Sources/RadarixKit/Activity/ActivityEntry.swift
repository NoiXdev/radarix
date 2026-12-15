import Foundation

/// One line of an item's activity: a comment, a review or a short event.
public struct ActivityEntry: Sendable, Equatable, Identifiable {
    /// GitHub's node or event id, or "commits-<first sha>" for a run of commits.
    public let id: String
    public let date: Date?
    /// Login.
    public let actor: String?
    public let avatarURL: URL?
    public let kind: Kind

    public enum Kind: Sendable, Equatable {
        case comment(html: String?, text: String?)
        /// `state` lowercased: approved, changes_requested, commented, dismissed.
        case review(state: String, html: String?, text: String?)
        /// A `line-commented` entry: review comments on lines of code.
        case codeComments(count: Int)
        /// A folded run of `committed` and `head_ref_force_pushed` entries.
        case commits(count: Int)
        case labeled(name: String, colorHex: String?), unlabeled(name: String, colorHex: String?)
        case assigned(login: String), unassigned(login: String)
        case closed(reason: String?), reopened, merged
        case renamed(from: String, to: String)
        case reviewRequested(login: String), reviewRequestRemoved(login: String)
        case crossReferenced(title: String, number: Int, url: URL)
        case referencedCommit(sha: String, url: URL)
        case readyForReview, convertedToDraft, locked, unlocked
    }

    public init(id: String, date: Date?, actor: String?, avatarURL: URL?, kind: Kind) {
        self.id = id
        self.date = date
        self.actor = actor
        self.avatarURL = avatarURL
        self.kind = kind
    }
}

/// One page of raw timeline entries, as activity.
public struct ActivityPage: Sendable, Equatable {
    /// Oldest first. May be fewer than the page's raw entries: some are hidden or folded.
    public let entries: [ActivityEntry]
    /// Page number for "Load older"; nil on the first page.
    public let olderPage: Int?

    public init(entries: [ActivityEntry], olderPage: Int?) {
        self.entries = entries
        self.olderPage = olderPage
    }
}

/// Turns timeline entries into activity entries.
public enum ActivityTimeline {
    /// Entries in timeline order. Unknown and hidden event types are dropped, and each run of
    /// `committed` and `head_ref_force_pushed` entries becomes one `.commits` entry. Only a shown
    /// entry ends a run: a hidden one between commits does not split it.
    static func entries(from items: [TimelineItemDTO], repo: RepoRef) -> [ActivityEntry] {
        var result: [ActivityEntry] = []
        var run: [TimelineItemDTO] = []

        func closeRun() {
            guard let first = run.first else { return }
            let firstSHA = first.sha ?? first.commitId ?? first.nodeId ?? first.id.map(String.init) ?? ""
            let actor = run.lazy.compactMap(\.actor).first { $0.login != nil }
            result.append(ActivityEntry(
                id: "commits-\(firstSHA)", date: run.last.flatMap(date(of:)),
                actor: actor?.login, avatarURL: avatarURL(actor), kind: .commits(count: run.count)))
            run = []
        }

        for item in items {
            if item.event == "committed" || item.event == "head_ref_force_pushed" {
                run.append(item)
                continue
            }
            guard let entry = entry(for: item, repo: repo) else { continue }
            closeRun()
            result.append(entry)
        }
        closeRun()
        return result
    }

    /// The entry for one non-commit timeline item; nil for hidden, unknown or incomplete ones.
    private static func entry(for item: TimelineItemDTO, repo: RepoRef) -> ActivityEntry? {
        let person = item.actor ?? item.user
        /// `id`, `user` and `raw` (the timestamp) default to the item's own.
        func make(_ kind: ActivityEntry.Kind, id: String? = nil, by user: TimelineItemDTO.User? = nil,
                  at raw: String? = nil) -> ActivityEntry? {
            guard let id = id ?? item.nodeId ?? item.id.map(String.init) else { return nil }
            let user = user ?? person
            return ActivityEntry(id: id, date: parseDate(raw ?? item.createdAt), actor: user?.login,
                                 avatarURL: avatarURL(user), kind: kind)
        }

        switch item.event {
        case "commented":
            return make(.comment(html: nonEmpty(item.bodyHtml), text: nonEmpty(item.body)))
        case "reviewed":
            guard let state = item.state?.lowercased() else { return nil }
            return make(.review(state: state, html: nonEmpty(item.bodyHtml), text: nonEmpty(item.body)),
                        by: item.user ?? item.actor, at: item.submittedAt)
        case "line-commented":
            guard let comments = item.comments, let first = comments.first else { return nil }
            return make(.codeComments(count: comments.count), id: item.nodeId ?? first.nodeId,
                        by: first.user, at: first.createdAt)
        case "labeled", "unlabeled":
            guard let name = item.label?.name else { return nil }
            let color = item.label?.color
            return make(item.event == "labeled" ? .labeled(name: name, colorHex: color) : .unlabeled(name: name, colorHex: color))
        case "assigned", "unassigned":
            guard let login = item.assignee?.login else { return nil }
            return make(item.event == "assigned" ? .assigned(login: login) : .unassigned(login: login))
        case "closed":
            return make(.closed(reason: nonEmpty(item.stateReason)))
        case "reopened":
            return make(.reopened)
        case "merged":
            return make(.merged)
        case "renamed":
            guard let from = item.rename?.from, let to = item.rename?.to else { return nil }
            return make(.renamed(from: from, to: to))
        case "review_requested", "review_request_removed":
            guard let login = item.requestedReviewer?.login ?? item.requestedTeam?.name else { return nil }
            return make(item.event == "review_requested" ? .reviewRequested(login: login) : .reviewRequestRemoved(login: login))
        case "cross-referenced":
            guard let issue = item.source?.issue, let title = issue.title, let number = issue.number,
                  let url = issue.htmlUrl.flatMap(URL.init(string:))
            else { return nil }
            // GitHub gives this entry no id of its own.
            let id = "cross-referenced-\(issue.nodeId ?? url.absoluteString)-\(item.createdAt ?? "")"
            return make(.crossReferenced(title: title, number: number, url: url), id: id)
        case "referenced":
            guard let sha = item.commitId,
                  let url = URL(string: "https://github.com/\(repo.owner)/\(repo.name)/commit/\(sha)")
            else { return nil }
            return make(.referencedCommit(sha: sha, url: url))
        case "ready_for_review":
            return make(.readyForReview)
        case "convert_to_draft":
            return make(.convertedToDraft)
        case "locked":
            return make(.locked)
        case "unlocked":
            return make(.unlocked)
        default:
            return nil
        }
    }

    private static func date(of item: TimelineItemDTO) -> Date? {
        parseDate(item.createdAt ?? item.submittedAt ?? item.committer?.date)
    }

    private static func avatarURL(_ user: TimelineItemDTO.User?) -> URL? {
        user?.avatarUrl.flatMap(URL.init(string:))
    }

    private static func nonEmpty(_ string: String?) -> String? {
        guard let string, !string.isEmpty else { return nil }
        return string
    }

    /// ISO 8601, with or without fractional seconds.
    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        if let date = try? Date(raw, strategy: .iso8601) { return date }
        return try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
