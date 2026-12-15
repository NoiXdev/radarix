import Foundation
import Testing
@testable import RadarixKit

struct ReplyDraftsTests {
    let a = ItemKey(repo: RepoID(rawValue: 1), number: 1)
    let b = ItemKey(repo: RepoID(rawValue: 1), number: 2)
    let other = ItemKey(repo: RepoID(rawValue: 2), number: 1)

    @Test func eachItemKeepsItsOwnDraft() {
        var drafts = ReplyDrafts()
        #expect(drafts[a] == "")
        drafts[a] = "for a"
        drafts[b] = "for b"
        #expect(drafts[a] == "for a")
        #expect(drafts[b] == "for b")
    }

    @Test func emptyTextDropsTheEntry() {
        var drafts = ReplyDrafts()
        drafts[a] = "x"
        drafts[a] = ""
        #expect(drafts.isEmpty)
    }

    /// A failed write never calls this, so the draft stays for when the item is shown again.
    @Test func sentTextIsRemovedOnlyWhileItIsStillTheDraft() {
        var drafts = ReplyDrafts()
        drafts[a] = "hello"
        drafts.removeSent("hello", for: a)
        #expect(drafts[a] == "")

        drafts[b] = "hello, and more"
        drafts.removeSent("hello", for: b)
        #expect(drafts[b] == "hello, and more")
    }

    @Test func removingReposKeepsTheOthers() {
        var drafts = ReplyDrafts()
        drafts[a] = "1"
        drafts[b] = "2"
        drafts[other] = "3"
        drafts.removeAll(inRepos: [RepoID(rawValue: 1)])
        #expect(drafts[a] == "")
        #expect(drafts[b] == "")
        #expect(drafts[other] == "3")
    }
}
