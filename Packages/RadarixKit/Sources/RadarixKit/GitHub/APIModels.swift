import Foundation

/// Wire shapes of the GitHub REST responses. Decoded with `convertFromSnakeCase` and `.iso8601`,
/// so properties use camelCase. Internal: the public surface is the model types.

struct UserDTO: Decodable {
    let id: Int64
    let login: String
}

struct OrgDTO: Decodable {
    let login: String
}

struct RepoDTO: Decodable {
    struct Owner: Decodable { let login: String }
    let id: Int64
    let name: String
    let owner: Owner
    let `private`: Bool
    let archived: Bool
    let fork: Bool
    // Counts the listing may omit decode as 0.
    let stargazersCount: Int?
    let forksCount: Int?
    let openIssuesCount: Int?
    let pushedAt: Date?
    let description: String?
    let language: String?
}

struct IssueDTO: Decodable {
    struct User: Decodable {
        let login: String
        let type: String
    }
    struct LabelDTO: Decodable {
        let name: String
        let color: String?
    }
    struct Assignee: Decodable { let login: String }
    struct PullRequestInfo: Decodable { let mergedAt: Date? }

    let number: Int
    let title: String
    let state: String
    let htmlUrl: URL
    /// Null for deleted accounts.
    let user: User?
    let labels: [LabelDTO]?
    let assignees: [Assignee]?
    let comments: Int
    let createdAt: Date
    let updatedAt: Date
    let body: String?
    let pullRequest: PullRequestInfo?
}

struct PullDTO: Decodable {
    struct Reviewer: Decodable { let login: String }
    let number: Int
    let draft: Bool?
    let requestedReviewers: [Reviewer]?
}

/// Timeline entries come in many shapes; everything is optional so unknown events never fail decoding.
/// Timestamps stay strings and are parsed leniently by the probe.
struct TimelineEntryDTO: Decodable {
    struct Login: Decodable { let login: String? }
    struct GitIdentity: Decodable { let date: String? }

    let event: String?
    let createdAt: String?
    let submittedAt: String?
    let actor: Login?
    let user: Login?
    let author: GitIdentity?
    let committer: GitIdentity?
}

/// One timeline entry with the fields the activity shows, as in GitHub's "Timeline events" docs.
/// Like `TimelineEntryDTO`, everything is optional and timestamps and URLs stay strings, so an
/// unknown or odd entry never fails the page. `bodyHtml` needs `application/vnd.github.full+json`
/// (or `html+json`, which then leaves out `body`).
struct TimelineItemDTO: Decodable {
    struct User: Decodable {
        let login: String?
        let avatarUrl: String?
    }
    struct GitIdentity: Decodable { let date: String? }
    struct LabelRef: Decodable {
        let name: String?
        let color: String?
    }
    struct Team: Decodable { let name: String? }
    struct Rename: Decodable {
        let from: String?
        let to: String?
    }
    /// A pull request review comment of a `line-commented` entry.
    struct LineComment: Decodable {
        let nodeId: String?
        let user: User?
        let createdAt: String?
    }
    struct Source: Decodable {
        struct Issue: Decodable {
            let nodeId: String?
            let number: Int?
            let title: String?
            let htmlUrl: String?
        }
        let issue: Issue?
    }

    let event: String?
    let id: Int64?
    let nodeId: String?
    let actor: User?
    let user: User?
    let createdAt: String?
    let submittedAt: String?
    let body: String?
    let bodyHtml: String?
    let state: String?
    let stateReason: String?
    let label: LabelRef?
    let assignee: User?
    let requestedReviewer: User?
    let requestedTeam: Team?
    let rename: Rename?
    let source: Source?
    let commitId: String?
    let sha: String?
    let committer: GitIdentity?
    let comments: [LineComment]?
}

extension IssueDTO {
    private static let excerptLength = 280
    /// GitHub's stand-in for deleted accounts.
    private static let ghost = Actor(login: "ghost", apiType: "User")

    func toItem(repo: RepoID) -> Item {
        let isPR = pullRequest != nil
        let status: ItemStatus
        if pullRequest?.mergedAt != nil {
            status = .merged
        } else if state == "closed" {
            status = .closed
        } else {
            status = .open
        }
        return Item(
            key: ItemKey(repo: repo, number: number),
            kind: isPR ? .pullRequest : .issue,
            title: title,
            url: htmlUrl,
            author: user.map { Actor(login: $0.login, apiType: $0.type) } ?? Self.ghost,
            status: status,
            isDraft: false,
            labels: (labels ?? []).map { Label(name: $0.name, colorHex: $0.color) },
            assignees: (assignees ?? []).map(\.login),
            requestedReviewers: [],
            commentCount: comments,
            createdAt: createdAt,
            updatedAt: updatedAt,
            bodyExcerpt: String((body ?? "").prefix(Self.excerptLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}
