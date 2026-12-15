import Foundation
import Testing
@testable import RadarixKit

private let base = "https://api.github.com"
private let repo = RepoRef(id: RepoID(rawValue: 1296269), owner: "octo", name: "hello-world", isPrivate: false, isArchived: false, isFork: false)

private func makeClient(_ stub: StubTransport) -> GitHubClient {
    GitHubClient(token: "tok", transport: stub)
}

private func timelineURL(page: Int?) -> String {
    "\(base)/repos/octo/hello-world/issues/7/timeline?" + (page.map { "page=\($0)&" } ?? "") + "per_page=100"
}

/// A `Link` header as GitHub sends it for the timeline: `/repositories/<id>/` URLs.
private func links(prev: Int? = nil, next: Int? = nil, last: Int? = nil) -> [String: String] {
    let rels = [("prev", prev), ("next", next), ("last", last)].compactMap { rel, page in
        page.map { "<\(base)/repositories/1296269/issues/7/timeline?per_page=100&page=\($0)>; rel=\"\(rel)\"" }
    }
    return ["Link": rels.joined(separator: ", ")]
}

/// `reopened` entries whose ids are the given numbers.
private func reopenedJSON(_ ids: ClosedRange<Int>) -> [String] {
    ids.map { #"{"event":"reopened","id":\#($0),"created_at":"2026-11-24T08:00:00Z"}"# }
}

@Suite struct GitHubAPITests {
    @Test func viewerDecodes() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/user", status: 200, body: try fixtureJSON("user"))
        let viewer = try await makeClient(stub).viewer()
        #expect(viewer == Viewer(id: AccountID(rawValue: 583231), login: "octo"))
    }

    @Test func ownersAreUserPlusOrgs() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/user", status: 200, body: try fixtureJSON("user"))
        await stub.enqueue("\(base)/user/orgs?per_page=100", status: 200, body: try fixtureJSON("orgs"))
        let owners = try await makeClient(stub).owners()
        #expect(owners == [
            OwnerRef(login: "octo", kind: .user),
            OwnerRef(login: "acme", kind: .organization),
            OwnerRef(login: "globex", kind: .organization),
        ])
    }

    @Test func userReposUseOwnerAffiliation() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/user/repos?affiliation=owner&sort=updated&direction=desc&per_page=100", status: 200, body: try fixtureJSON("repos"))
        await stub.enqueue("\(base)/orgs/acme/repos?type=all&sort=updated&direction=desc&per_page=100", status: 200, body: try fixtureJSON("repos"))
        let client = makeClient(stub)

        guard case .fresh(let repos) = try await client.repositories(of: OwnerRef(login: "octo", kind: .user)) else {
            Issue.record("expected fresh"); return
        }
        #expect(repos.count == 2)
        #expect(repos.map(\.ref)[0] == RepoRef(id: RepoID(rawValue: 1296269), owner: "octo", name: "hello-world", isPrivate: false, isArchived: false, isFork: false))
        #expect(repos.map(\.ref)[1] == RepoRef(id: RepoID(rawValue: 1296270), owner: "octo", name: "secret-sauce", isPrivate: true, isArchived: true, isFork: true))

        guard case .fresh = try await client.repositories(of: OwnerRef(login: "acme", kind: .organization)) else {
            Issue.record("expected fresh"); return
        }
    }

    @Test func repositoriesDecodeStats() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/user/repos?affiliation=owner&sort=updated&direction=desc&per_page=100", status: 200, body: try fixtureJSON("repos"))
        guard case .fresh(let listings) = try await makeClient(stub).repositories(of: OwnerRef(login: "octo", kind: .user)) else {
            Issue.record("expected fresh"); return
        }
        #expect(listings.map(\.ref.name) == ["hello-world", "secret-sauce"])
        let hello = listings[0].stats
        #expect(hello.stars == 1420)
        #expect(hello.forks == 87)
        #expect(hello.openIssuesAndPulls == 12)
        #expect(hello.language == "Swift")
        #expect(hello.description == "My first repository")
        #expect(hello.pushedAt == Date(timeIntervalSince1970: 1_772_619_630))
        #expect(listings[1].stats == RepoStats())
    }

    @Test func baselineQueryRequestsOpenItems() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/repos/octo/hello-world/issues?state=open&sort=updated&direction=desc&per_page=100", status: 200, body: "[]")
        guard case .fresh(let items) = try await makeClient(stub).items(in: repo, query: .openForBaseline) else {
            Issue.record("expected fresh"); return
        }
        #expect(items.isEmpty)
    }

    @Test func baselineIsNeverConditional() async throws {
        let stub = StubTransport()
        let url = "\(base)/repos/octo/hello-world/issues?state=open&sort=updated&direction=desc&per_page=100"
        await stub.enqueue(url, status: 200, headers: ["ETag": "\"b1\""], body: "[]")
        await stub.enqueue(url, status: 200, headers: ["ETag": "\"b2\""], body: "[]")
        let client = makeClient(stub)

        guard case .fresh = try await client.items(in: repo, query: .openForBaseline) else { Issue.record("expected fresh"); return }
        guard case .fresh = try await client.items(in: repo, query: .openForBaseline) else { Issue.record("expected fresh"); return }

        let sent = await stub.sent
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })

        // The baseline's ETag was not stored either: a conditional request for the same URL goes out plain.
        await stub.enqueue(url, status: 200, body: "[]")
        let _: Fetch<[IssueDTO]> = try await client.getAllPagesConditional(
            "/repos/octo/hello-world/issues",
            query: [URLQueryItem(name: "state", value: "open"), URLQueryItem(name: "sort", value: "updated"),
                    URLQueryItem(name: "direction", value: "desc")])
        #expect(await stub.sent[2].value(forHTTPHeaderField: "If-None-Match") == nil)
    }

    @Test func forgetConditionalStateOnlyAffectsThatRepo() async throws {
        let stub = StubTransport()
        let client = makeClient(stub)
        let paths = ["/repos/octo/hello-world/pulls", "/repos/octo/hello-world-two/pulls", "/repos/other/hello-world/pulls"]
        for path in paths {
            await stub.enqueue("\(base)\(path)?per_page=100", status: 200, headers: ["ETag": "\"\(path)\""], body: "[]")
            await stub.enqueue("\(base)\(path)?per_page=100", status: 200, body: "[]")
            let _: Fetch<[PullDTO]> = try await client.getAllPagesConditional(path, query: [])
        }

        // Owner and name match case-insensitively; `hello-world` must not match `hello-world-two`.
        let differentCase = RepoRef(id: repo.id, owner: "Octo", name: "Hello-World", isPrivate: false, isArchived: false, isFork: false)
        await client.forgetConditionalState(for: differentCase)
        for path in paths {
            let _: Fetch<[PullDTO]> = try await client.getAllPagesConditional(path, query: [])
        }

        let resent = await stub.sent.suffix(3).map { $0.value(forHTTPHeaderField: "If-None-Match") }
        #expect(resent == [nil, "\"\(paths[1])\"", "\"\(paths[2])\""])
    }

    @Test func changedQueryRequestsAllStatesSince() async throws {
        let stub = StubTransport()
        let since = Date(timeIntervalSince1970: 1_795_507_200.4) // fractional part must be dropped
        let stamp = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_795_507_200))
        #expect(stamp.hasSuffix("Z"))
        let url = "\(base)/repos/octo/hello-world/issues?state=all&sort=updated&direction=desc&since=\(stamp)&per_page=100"
        await stub.enqueue(url, status: 200, headers: ["ETag": "\"e\""], body: "[]")
        await stub.enqueue(url, status: 304)
        let client = makeClient(stub)
        guard case .fresh = try await client.items(in: repo, query: .changed(since: since)) else { Issue.record("expected fresh"); return }
        // Same Date yields the same URL, so the ETag is reused.
        guard case .notModified = try await client.items(in: repo, query: .changed(since: since)) else { Issue.record("expected notModified"); return }
        #expect(await stub.sent[1].value(forHTTPHeaderField: "If-None-Match") == "\"e\"")
    }

    @Test func issuesMapKindStatusAndBot() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/repos/octo/hello-world/issues?state=open&sort=updated&direction=desc&per_page=100", status: 200, body: try fixtureJSON("issues"))
        guard case .fresh(let items) = try await makeClient(stub).items(in: repo, query: .openForBaseline) else {
            Issue.record("expected fresh"); return
        }
        #expect(items.count == 4)

        let issue = items[0]
        #expect(issue.key == ItemKey(repo: repo.id, number: 7))
        #expect(issue.kind == .issue)
        #expect(issue.status == .open)
        #expect(issue.author == Actor(login: "alice", apiType: "User"))
        #expect(issue.labels == [Label(name: "bug", colorHex: "d73a4a"), Label(name: "help wanted", colorHex: "008672")])
        #expect(issue.assignees == ["bob"])
        #expect(issue.commentCount == 3)
        #expect(issue.url.absoluteString == "https://github.com/octo/hello-world/issues/7")
        #expect(issue.bodyExcerpt == String(repeating: "x", count: 280))
        #expect(issue.createdAt == ISO8601DateFormatter().date(from: "2026-11-20T09:00:00Z"))
        #expect(issue.isDraft == false)
        #expect(issue.requestedReviewers.isEmpty)

        let merged = items[1]
        #expect(merged.kind == .pullRequest)
        #expect(merged.status == .merged)
        #expect(merged.bodyExcerpt == "")

        let bot = items[2]
        #expect(bot.kind == .pullRequest)
        #expect(bot.status == .open)
        #expect(bot.author.isBot)
        #expect(bot.author.botDisplayName == "Dependabot")

        #expect(items[3].status == .closed)
    }

    @Test func issueFromDeletedAccountDecodesAsGhost() async throws {
        let stub = StubTransport()
        let body = """
        [{"number": 5, "title": "Orphan", "state": "open", "html_url": "https://github.com/octo/hello-world/issues/5",
          "user": null, "comments": 0, "created_at": "2026-11-20T09:00:00Z", "updated_at": "2026-11-21T09:00:00Z"},
         {"number": 6, "title": "Colorless", "state": "open", "html_url": "https://github.com/octo/hello-world/issues/6",
          "user": {"login": "alice", "type": "User"}, "labels": [{"name": "triage", "color": null}], "assignees": null,
          "comments": 1, "created_at": "2026-11-20T09:00:00Z", "updated_at": "2026-11-21T09:00:00Z", "body": null}]
        """
        await stub.enqueue("\(base)/repos/octo/hello-world/issues?state=open&sort=updated&direction=desc&per_page=100", status: 200, body: body)
        guard case .fresh(let items) = try await makeClient(stub).items(in: repo, query: .openForBaseline) else {
            Issue.record("expected fresh"); return
        }
        #expect(items.count == 2)
        #expect(items[0].author == Actor(login: "ghost", apiType: "User"))
        #expect(items[0].labels.isEmpty)
        #expect(items[0].assignees.isEmpty)
        #expect(items[1].labels == [Label(name: "triage", colorHex: nil)])
        #expect(items[1].assignees.isEmpty)
    }

    @Test func pullDetailsKeyedByNumber() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/repos/octo/hello-world/pulls?state=open&sort=updated&direction=desc&per_page=100", status: 200, body: try fixtureJSON("pulls"))
        guard case .fresh(let details) = try await makeClient(stub).openPullDetails(in: repo) else {
            Issue.record("expected fresh"); return
        }
        #expect(details == [
            9: PullDetails(isDraft: true, requestedReviewers: ["bob", "dana"]),
            11: PullDetails(isDraft: false, requestedReviewers: []),
        ])
    }

    @Test func rateLimitReturnsLatest() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/user", status: 200, headers: [
            "X-RateLimit-Limit": "5000", "X-RateLimit-Remaining": "4990", "X-RateLimit-Reset": "1795500000",
        ], body: try fixtureJSON("user"))
        let client = makeClient(stub)
        #expect(await client.rateLimit() == nil)
        _ = try await client.viewer()
        #expect(await client.rateLimit()?.remaining == 4990)
    }

    @Test func timelinePageAsksForFullBodiesAndNewestPage() async throws {
        let stub = StubTransport()
        let first = timelineURL(page: nil)
        let last = timelineURL(page: 3)
        await stub.enqueue(first, status: 200, headers: links(next: 2, last: 3),
                           body: #"[{"event":"commented","id":1,"body":"old","created_at":"2026-11-24T08:00:00Z"}]"#)
        // Exactly 20 raw entries: not short, so page 2 is not fetched.
        let newest = [#"{"event":"commented","id":2,"body":"new","body_html":"<p>new</p>","created_at":"2026-11-25T08:00:00Z"}"#]
            + reopenedJSON(3...21)
        await stub.enqueue(last, status: 200, headers: links(prev: 2), body: "[\(newest.joined(separator: ","))]")

        let page = try await makeClient(stub).timelinePage(number: 7, in: repo, page: nil)

        #expect(page.olderPage == 2)
        #expect(page.entries.count == 20)
        #expect(page.entries.first?.kind == .comment(html: "<p>new</p>", text: "new"))
        let sent = await stub.sent
        #expect(sent.map { $0.url?.absoluteString } == [first, last])
        for request in sent {
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.full+json")
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "per_page", value: "100")))
        }
    }

    @Test func shortNewestPageIsFilledWithThePageBefore() async throws {
        let stub = StubTransport()
        await stub.enqueue(timelineURL(page: nil), status: 200, headers: links(next: 2, last: 3), body: "[]")
        await stub.enqueue(timelineURL(page: 3), status: 200, headers: links(prev: 2),
                           body: "[\(reopenedJSON(101...101).joined(separator: ","))]")
        await stub.enqueue(timelineURL(page: 2), status: 200, headers: links(prev: 1, next: 3, last: 3),
                           body: "[\(reopenedJSON(1...100).joined(separator: ","))]")

        let page = try await makeClient(stub).timelinePage(number: 7, in: repo, page: nil)

        #expect(page.entries.map(\.id) == (1...101).map(String.init))
        #expect(page.olderPage == 1)
        #expect(await stub.sent.map { $0.url?.absoluteString } == [timelineURL(page: nil), timelineURL(page: 3), timelineURL(page: 2)])
    }

    @Test func shortNewestPageFilledWithPageOneHasNoOlderPage() async throws {
        let stub = StubTransport()
        await stub.enqueue(timelineURL(page: nil), status: 200, headers: links(next: 2, last: 2),
                           body: "[\(reopenedJSON(1...100).joined(separator: ","))]")
        await stub.enqueue(timelineURL(page: 2), status: 200, headers: links(prev: 1),
                           body: "[\(reopenedJSON(101...101).joined(separator: ","))]")

        let page = try await makeClient(stub).timelinePage(number: 7, in: repo, page: nil)

        #expect(page.entries.map(\.id) == (1...101).map(String.init))
        #expect(page.olderPage == nil)
        // Page 1 was already fetched first: no second request for it.
        #expect(await stub.sent.count == 2)
    }

    @Test func shortNewestPageFoldsACommitRunAcrossBothPages() async throws {
        let stub = StubTransport()
        let commits = (1...100).map { #"{"event":"committed","sha":"c\#($0)"}"# }
        await stub.enqueue(timelineURL(page: nil), status: 200, headers: links(next: 2, last: 2),
                           body: "[\(commits.joined(separator: ","))]")
        await stub.enqueue(timelineURL(page: 2), status: 200, headers: links(prev: 1),
                           body: #"[{"event":"committed","sha":"c101"}]"#)

        let page = try await makeClient(stub).timelinePage(number: 7, in: repo, page: nil)

        #expect(page.entries.map(\.kind) == [.commits(count: 101)])
    }

    @Test func timelinePageOnASinglePageHasNoOlderPage() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/repos/octo/hello-world/issues/7/timeline?per_page=100", status: 200,
                           body: #"[{"event":"reopened","id":1,"created_at":"2026-11-24T08:00:00Z"}]"#)

        let page = try await makeClient(stub).timelinePage(number: 7, in: repo, page: nil)

        #expect(page.olderPage == nil)
        #expect(page.entries.map(\.kind) == [.reopened])
        #expect(await stub.sent.count == 1)
    }

    @Test func timelinePageAsksForTheGivenPage() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(base)/repos/octo/hello-world/issues/7/timeline?page=2&per_page=100", status: 200, headers: [
            "Link": #"<\#(base)/repositories/1296269/issues/7/timeline?per_page=100&page=1>; rel="prev""#,
        ], body: "[]")

        let page = try await makeClient(stub).timelinePage(number: 7, in: repo, page: 2)

        #expect(page == ActivityPage(entries: [], olderPage: 1))
        #expect(await stub.sent.count == 1)
    }
}

@Suite struct RenderedBodyTests {
    private let url = "https://api.github.com/repos/octo/hello-world/issues/7"

    @Test func renderedBodyRequestsHTML() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 200, body: #"{"body_html":"<p>Hi</p>"}"#)
        let html = try await makeClient(stub).renderedBody(number: 7, in: repo)
        #expect(html == "<p>Hi</p>")
        let request = try #require(await stub.sent.first)
        #expect(request.url?.path == "/repos/octo/hello-world/issues/7")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.html+json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
    }

    @Test func renderedBodyNullIsNil() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 200, body: #"{"body_html":null}"#)
        #expect(try await makeClient(stub).renderedBody(number: 7, in: repo) == nil)
    }

    @Test func renderedBodyEmptyIsNil() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 200, body: #"{"body_html":""}"#)
        #expect(try await makeClient(stub).renderedBody(number: 7, in: repo) == nil)
    }
}

@Suite struct AssignTests {
    private let url = "https://api.github.com/repos/octo/hello-world/issues/7/assignees"

    @Test func assignSendsPOSTWithBody() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 201, body: #"{"assignees":[{"login":"Octo"},{"login":"bob"}]}"#)
        let logins = try await makeClient(stub).setAssigned(true, login: "octo", number: 7, in: repo)
        #expect(logins == ["Octo", "bob"])
        let request = try #require(await stub.sent.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/repos/octo/hello-world/issues/7/assignees")
        let body = try #require(request.httpBody)
        #expect(try JSONSerialization.jsonObject(with: body) as? [String: [String]] == ["assignees": ["octo"]])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
    }

    @Test func unassignSendsDELETE() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 200, body: #"{"assignees":[{"login":"bob"}]}"#)
        let logins = try await makeClient(stub).setAssigned(false, login: "octo", number: 7, in: repo)
        #expect(logins == ["bob"])
        let request = try #require(await stub.sent.first)
        #expect(request.httpMethod == "DELETE")
        #expect(request.httpBody != nil)
    }

    @Test func assignSilentlyDroppedIsNotPermitted() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 201, body: #"{"assignees":[]}"#)
        await #expect(throws: AssignError.notPermitted) {
            try await makeClient(stub).setAssigned(true, login: "octo", number: 7, in: repo)
        }
    }

    @Test func unassignStillListedIsNotPermitted() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 200, body: #"{"assignees":[{"login":"OCTO"}]}"#)
        await #expect(throws: AssignError.notPermitted) {
            try await makeClient(stub).setAssigned(false, login: "octo", number: 7, in: repo)
        }
    }

    @Test func assign403And404AreNotPermitted() async throws {
        for status in [403, 404] {
            let stub = StubTransport()
            await stub.enqueue(url, status: status, body: #"{"message":"nope"}"#)
            await #expect(throws: AssignError.notPermitted) {
                try await makeClient(stub).setAssigned(true, login: "octo", number: 7, in: repo)
            }
        }
    }

    @Test func rateLimited403OnAssignStaysRateLimited() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1795500000"], body: #"{"message":"rate limit"}"#)
        let client = makeClient(stub)
        do {
            _ = try await client.setAssigned(true, login: "octo", number: 7, in: repo)
            Issue.record("expected a throw")
        } catch let error as GitHubError {
            guard case .rateLimited = error else { Issue.record("got \(error)"); return }
        } catch {
            Issue.record("wrong error \(error)")
        }
    }

    @Test func assignOtherErrorsKeepGitHubError() async throws {
        let stub = StubTransport()
        await stub.enqueue(url, status: 401)
        await stub.enqueue(url, status: 500)
        let client = makeClient(stub)
        await #expect(throws: GitHubError.unauthorized) {
            try await client.setAssigned(true, login: "octo", number: 7, in: repo)
        }
        await #expect(throws: GitHubError.http(500)) {
            try await client.setAssigned(true, login: "octo", number: 7, in: repo)
        }
    }
}

@Suite struct ItemWriteTests {
    private let repo = RepoRef.fixture(id: 9, owner: "o", name: "r")
    private let issueURL = "https://api.github.com/repos/o/r/issues/7"

    /// Issue 7 as `GET /issues/7` answers it.
    private func issueJSON(state: String = "open", comments: Int = 4, pull: Bool = false) -> String {
        #"{"number":7,"title":"Crash","state":"\#(state)","html_url":"https://github.com/o/r/issues/7","#
            + #""user":{"login":"alice","type":"User"},"labels":[],"assignees":[],"comments":\#(comments),"#
            + #""created_at":"2026-11-20T09:00:00Z","updated_at":"2026-11-23T10:30:00Z","body":"text""#
            + (pull ? #","pull_request":{"merged_at":null}}"# : "}")
    }

    private func jsonBody(_ request: URLRequest) throws -> [String: String]? {
        try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: String]
    }

    @Test func commentPostsBodyThenReadsItem() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(issueURL)/comments", status: 201, body: #"{"id":1,"body":"hi"}"#)
        await stub.enqueue(issueURL, status: 200, body: issueJSON(comments: 4))

        let item = try #require(await GitHubClient(token: "tok", transport: stub).comment("hi", number: 7, in: repo))

        #expect(item.commentCount == 4)
        #expect(item.key == ItemKey(repo: repo.id, number: 7))
        #expect(item.updatedAt == ISO8601DateFormatter().date(from: "2026-11-23T10:30:00Z"))
        let sent = await stub.sent
        #expect(sent.map(\.httpMethod) == ["POST", "GET"])
        #expect(sent.first?.url?.path == "/repos/o/r/issues/7/comments")
        #expect(try jsonBody(sent[0]) == ["body": "hi"])
        #expect(sent.first?.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(sent.last?.url?.path == "/repos/o/r/issues/7")
    }

    @Test func closeIssueSendsStateReason() async throws {
        let stub = StubTransport()
        await stub.enqueue(issueURL, status: 200, body: issueJSON(state: "closed"))
        await stub.enqueue(issueURL, status: 200, body: issueJSON(state: "closed"))

        let item = try #require(await GitHubClient(token: "tok", transport: stub)
            .setState(.close(.notPlanned), number: 7, kind: .issue, in: repo))

        #expect(item.status == .closed)
        let sent = await stub.sent
        #expect(sent.map(\.httpMethod) == ["PATCH", "GET"])
        #expect(sent.first?.url?.path == "/repos/o/r/issues/7")
        #expect(try jsonBody(sent[0]) == ["state": "closed", "state_reason": "not_planned"])
    }

    @Test func closeIssueWithoutReasonSendsStateOnly() async throws {
        let stub = StubTransport()
        await stub.enqueue(issueURL, status: 200, body: issueJSON(state: "closed"))
        await stub.enqueue(issueURL, status: 200, body: issueJSON(state: "closed"))

        _ = try await GitHubClient(token: "tok", transport: stub).setState(.close(nil), number: 7, kind: .issue, in: repo)

        #expect(try jsonBody(try #require(await stub.sent.first)) == ["state": "closed"])
    }

    @Test func reopenPullUsesPullsEndpoint() async throws {
        let stub = StubTransport()
        await stub.enqueue("https://api.github.com/repos/o/r/pulls/7", status: 200, body: #"{"number":7,"state":"open"}"#)
        await stub.enqueue(issueURL, status: 200, body: issueJSON(pull: true))

        let item = try #require(await GitHubClient(token: "tok", transport: stub)
            .setState(.reopen, number: 7, kind: .pullRequest, in: repo))

        #expect(item.status == .open)
        #expect(item.kind == .pullRequest)
        let sent = await stub.sent
        #expect(sent.map(\.httpMethod) == ["PATCH", "GET"])
        #expect(sent.first?.url?.path == "/repos/o/r/pulls/7")
        #expect(try jsonBody(sent[0]) == ["state": "open"])
        #expect(sent.last?.url?.path == "/repos/o/r/issues/7")
    }

    @Test func writeErrorsMap() async throws {
        for (status, expected) in [(403, ItemWriteError.notPermitted), (404, .notPermitted), (422, .refused)] {
            let stub = StubTransport()
            await stub.enqueue("\(issueURL)/comments", status: status, body: #"{"message":"nope"}"#)
            await stub.enqueue("https://api.github.com/repos/o/r/pulls/7", status: status, body: #"{"message":"nope"}"#)
            let client = GitHubClient(token: "tok", transport: stub)
            await #expect(throws: expected) { try await client.comment("hi", number: 7, in: repo) }
            await #expect(throws: expected) {
                try await client.setState(.reopen, number: 7, kind: .pullRequest, in: repo)
            }
            // No follow-up read after a refused write.
            #expect(await stub.sent.allSatisfy { $0.httpMethod != "GET" })
        }
    }

    @Test func commentThatLandsButCannotBeReadReturnsNil() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(issueURL)/comments", status: 201, body: #"{"id":1,"body":"hi"}"#)
        await stub.enqueue(issueURL, status: 500)

        let item = try await GitHubClient(token: "tok", transport: stub).comment("hi", number: 7, in: repo)

        #expect(item == nil)
        #expect(await stub.sent.map(\.httpMethod) == ["POST", "GET"])
    }

    @Test func closeThatLandsButCannotBeReadReturnsNil() async throws {
        let stub = StubTransport()
        await stub.enqueue(issueURL, status: 200, body: issueJSON(state: "closed"))
        await stub.enqueue(issueURL, failure: URLError(.notConnectedToInternet))

        let item = try await GitHubClient(token: "tok", transport: stub)
            .setState(.close(.completed), number: 7, kind: .issue, in: repo)

        #expect(item == nil)
        #expect(await stub.sent.map(\.httpMethod) == ["PATCH", "GET"])
    }

    @Test func otherWriteErrorsPassThrough() async throws {
        let stub = StubTransport()
        await stub.enqueue("\(issueURL)/comments", status: 500)
        await stub.enqueue("\(issueURL)/comments", status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1795500000"])
        let client = GitHubClient(token: "tok", transport: stub)
        await #expect(throws: GitHubError.http(500)) { try await client.comment("hi", number: 7, in: repo) }
        await #expect(throws: GitHubError.rateLimited(resetAt: Date(timeIntervalSince1970: 1_795_500_000))) {
            try await client.comment("hi", number: 7, in: repo)
        }
    }
}
