import Foundation
import Testing
@testable import RadarixKit

@Suite("ActivityPageRenderer")
struct ActivityPageRendererTests {
    let itemURL = URL(string: "https://github.com/o/r/pull/1")!

    var text: ActivityText {
        ActivityText(
            line: { kind in
                switch kind {
                case .locked: nil
                case .labeled: "added label"
                case let .commits(count): "pushed \(count) commits"
                default: "event"
                }
            },
            review: { $0 },
            date: { _ in "today" },
            codeCommentsLink: { "commented on code (\($0))" })
    }

    func entry(_ kind: ActivityEntry.Kind, actor: String? = "ann", avatar: String? = nil, id: String = "1") -> ActivityEntry {
        ActivityEntry(id: id, date: nil, actor: actor, avatarURL: avatar.flatMap(URL.init(string:)), kind: kind)
    }

    func render(_ entries: [ActivityEntry], description: String? = nil) -> String {
        ActivityPageRenderer.html(entries: entries, descriptionHTML: description, itemURL: itemURL, text: text)
    }

    @Test func escapesEverythingButBodyHTML() {
        let page = render([
            entry(.comment(html: nil, text: "<script>"), actor: "<b>x</b>"),
            entry(.labeled(name: "a\"b<", colorHex: "ff0000"), id: "2"),
        ])
        #expect(page.contains("&lt;b&gt;x&lt;/b&gt;"))
        #expect(page.contains("a&quot;b&lt;"))
        #expect(page.contains("&lt;script&gt;"))
        #expect(!page.contains("<script>"))
    }

    @Test func badColorIsNotPutInTheStyle() {
        let page = render([entry(.labeled(name: "x", colorHex: "red;\"><script>"))])
        #expect(!page.contains("<script>"))
        #expect(!page.contains("--c:"))
    }

    @Test func fullwidthHexDigitsAreNotAColor() {
        let page = render([entry(.labeled(name: "x", colorHex: "\u{FF46}\u{FF46}\u{FF10}\u{FF10}\u{FF10}\u{FF10}"))])
        #expect(!page.contains("--c:"))
        #expect(page.contains("<span class=\"chip\">x</span>"))
    }

    @Test func reviewHeadingIsEscaped() {
        let page = render([entry(.review(state: "<b>\"approved", html: nil, text: "ok"))])
        #expect(page.contains("<span class=\"what\">&lt;b&gt;&quot;approved</span>"))
        #expect(!page.contains("<b>\"approved"))
    }

    @Test func linkURLIsEscapedInTheHref() throws {
        let url = try #require(URL(string: "https://github.com/o/r/commit/a\"b'c?d=1&e=2"))
        let page = render([entry(.referencedCommit(sha: "abc", url: url))])
        let start = try #require(page.range(of: "<a href=\"")).upperBound
        let href = String(page[start...].prefix { $0 != "\"" })
        #expect(href.hasPrefix("https://github.com/o/r/commit/a"))
        #expect(href.hasSuffix("&#39;c?d=1&amp;e=2"))
        #expect(!href.contains("'"))
        #expect(!href.contains("<"))
        #expect(page.contains("\(href)\">event</a>"))
    }

    @Test func unlabeledRendersItsChip() {
        let page = render([entry(.unlabeled(name: "<bug>", colorHex: "00ff00"))])
        #expect(page.contains("class=\"event\""))
        #expect(page.contains("<span class=\"chip tinted\" style=\"--c: #00ff00\">&lt;bug&gt;</span>"))
    }

    @Test func emptyDescriptionAddsNoOpeningCard() {
        #expect(!render([], description: "").contains("card opening"))
        #expect(render([], description: "<p>x</p>").contains("card opening"))
    }

    @Test func keepsThePolicyOfTheDescriptionPage() throws {
        let reference = DescriptionPage.html(body: "")
        let marker = "Content-Security-Policy\" content=\""
        let start = try #require(reference.range(of: marker)).upperBound
        let policy = String(reference[start...].prefix { $0 != "\"" })
        #expect(!policy.isEmpty)
        #expect(render([]).contains("Content-Security-Policy\" content=\"\(policy)\""))
    }

    @Test func descriptionComesFirst() throws {
        let page = render([entry(.comment(html: "<p>COMMENT</p>", text: nil))], description: "<p>OPENING</p>")
        let opening = try #require(page.range(of: "OPENING")).lowerBound
        let comment = try #require(page.range(of: "COMMENT")).lowerBound
        #expect(opening < comment)
    }

    @Test func commentHTMLIsInsertedUnescaped() {
        #expect(render([entry(.comment(html: "<p>hi <b>there</b></p>", text: "plain"))]).contains("<p>hi <b>there</b></p>"))
    }

    @Test func plainTextKeepsLineBreaks() {
        #expect(render([entry(.comment(html: nil, text: "a\nb"))]).contains("a<br>b"))
    }

    @Test func commitRunAndCodeCommentsRender() {
        let page = render([entry(.commits(count: 3), actor: nil), entry(.codeComments(count: 2), id: "2")])
        #expect(page.contains("pushed 3 commits"))
        #expect(page.contains("<a href=\"https://github.com/o/r/pull/1\">commented on code (2)</a>"))
    }

    @Test func hiddenLineIsLeftOut() {
        #expect(!render([entry(.locked)]).contains("class=\"event\""))
    }

    @Test func avatarUsesHTTPS() {
        let page = render([
            entry(.comment(html: nil, text: "a"), avatar: "https://avatars.githubusercontent.com/u/1"),
            entry(.comment(html: nil, text: "b"), avatar: "http://evil.example/x.png", id: "2"),
        ])
        #expect(page.contains("<img class=\"avatar\" src=\"https://avatars.githubusercontent.com/u/1\""))
        #expect(!page.contains("evil.example"))
    }

    @Test func deletedAccountRendersAsGhost() {
        #expect(render([entry(.comment(html: nil, text: "a"), actor: nil)]).contains("ghost"))
    }
}
