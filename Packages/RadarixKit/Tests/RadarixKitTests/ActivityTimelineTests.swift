import Foundation
import Testing
@testable import RadarixKit

private let repo = RepoRef(id: RepoID(rawValue: 1296269), owner: "octo", name: "hello-world", isPrivate: false, isArchived: false, isFork: false)

/// Decodes timeline JSON the way `GitHubClient` does.
private func timeline(_ json: String) throws -> [TimelineItemDTO] {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode([TimelineItemDTO].self, from: Data(json.utf8))
}

private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

@Suite struct ActivityTimelineTests {
    @Test func fixtureMapsToEntries() throws {
        let entries = ActivityTimeline.entries(from: try timeline(try fixtureJSON("timeline-activity")), repo: repo)

        #expect(entries.map(\.kind) == [
            .comment(html: "<p>Looks <strong>good</strong></p>", text: "Looks **good**"),
            .review(state: "approved", html: "<p>Ship it</p>", text: "Ship it"),
            .codeComments(count: 2),
            .labeled(name: "bug", colorHex: "d73a4a"),
            .closed(reason: nil),
            .crossReferenced(title: "Follow-up", number: 12, url: URL(string: "https://github.com/octo/other/issues/12")!),
            .referencedCommit(
                sha: "abc1234def5678abc1234def5678abc1234def56",
                url: URL(string: "https://github.com/octo/hello-world/commit/abc1234def5678abc1234def5678abc1234def56")!),
            .commits(count: 4),
        ])

        let comment = entries[0]
        #expect(comment.id == "IC_kwDOAAABAA")
        #expect(comment.actor == "alice")
        #expect(comment.avatarURL == URL(string: "https://avatars.githubusercontent.com/u/1?v=4"))
        #expect(comment.date == date("2026-11-24T08:00:00Z"))

        let review = entries[1]
        #expect(review.actor == "bob")
        #expect(review.date == date("2026-11-24T09:00:00Z"))

        let codeComments = entries[2]
        #expect(codeComments.actor == "bob")
        #expect(codeComments.date == date("2026-11-24T09:01:00Z"))

        #expect(entries[5].actor == "carol")
        #expect(entries[7].id == "commits-1111111111111111111111111111111111111111")
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    @Test func commitRunIsOneEntry() throws {
        let commits = (0..<120).map { i in
            #"{"event":"committed","sha":"sha\#(i)","committer":{"date":"2026-11-24T14:00:00Z"}}"#
        }
        let entries = ActivityTimeline.entries(from: try timeline("[\(commits.joined(separator: ","))]"), repo: repo)
        #expect(entries.map(\.kind) == [.commits(count: 120)])
        #expect(entries.first?.id == "commits-sha0")
    }

    @Test func hiddenEventDoesNotSplitACommitRun() throws {
        let json = """
        [
          {"event":"committed","sha":"a1"},
          {"event":"subscribed","id":1,"actor":{"login":"a"}},
          {"event":"committed","sha":"a2"},
          {"event":"reopened","id":2,"actor":{"login":"a"}},
          {"event":"committed","sha":"a3"}
        ]
        """
        let entries = ActivityTimeline.entries(from: try timeline(json), repo: repo)
        #expect(entries.map(\.kind) == [.commits(count: 2), .reopened, .commits(count: 1)])
        #expect(entries.map(\.id) == ["commits-a1", "2", "commits-a3"])
    }

    @Test func onlyHiddenEventsGiveNoEntries() throws {
        let subscribed = #"{"event":"subscribed","id":1,"actor":{"login":"a"},"created_at":"2026-11-24T14:00:00Z"}"#
        let entries = ActivityTimeline.entries(from: try timeline("[\(subscribed),\(subscribed),\(subscribed)]"), repo: repo)
        #expect(entries.isEmpty)
    }

    @Test func commentWithoutHTMLKeepsText() throws {
        let entries = ActivityTimeline.entries(
            from: try timeline(#"[{"event":"commented","id":1,"body":"a<b","created_at":"2026-11-24T14:00:00Z"}]"#), repo: repo)
        #expect(entries.map(\.kind) == [.comment(html: nil, text: "a<b")])
    }
}
