import Foundation

/// The words of the activity page. The app supplies them localized; the renderer owns markup and escaping.
public struct ActivityText: Sendable {
    /// One line for an entry that is not a comment or review body, e.g. "added label bug"; nil hides it.
    public var line: @Sendable (ActivityEntry.Kind) -> String?
    /// Review heading such as "approved"; the renderer prefixes the login.
    public var review: @Sendable (String) -> String
    public var date: @Sendable (Date) -> String
    /// "commented on code (2)".
    public var codeCommentsLink: @Sendable (Int) -> String

    public init(
        line: @escaping @Sendable (ActivityEntry.Kind) -> String?,
        review: @escaping @Sendable (String) -> String,
        date: @escaping @Sendable (Date) -> String,
        codeCommentsLink: @escaping @Sendable (Int) -> String
    ) {
        self.line = line
        self.review = review
        self.date = date
        self.codeCommentsLink = codeCommentsLink
    }
}

/// An item's activity as a page, under `DescriptionPage`'s policy.
///
/// Every GitHub-supplied string is escaped except a comment's `body_html`, which is inserted as the
/// description is.
public enum ActivityPageRenderer {
    public static func html(
        entries: [ActivityEntry], descriptionHTML: String?, itemURL: URL, text: ActivityText
    ) -> String {
        var body = ""
        if let descriptionHTML, !descriptionHTML.isEmpty {
            body += "<div class=\"card opening\"><div class=\"body\">\(descriptionHTML)</div></div>\n"
        }
        for entry in entries {
            body += render(entry, itemURL: itemURL, text: text)
        }
        return DescriptionPage.html(body: body, extraCSS: css)
    }

    private static func render(_ entry: ActivityEntry, itemURL: URL, text: ActivityText) -> String {
        switch entry.kind {
        case let .comment(html, plain):
            return card(entry, heading: nil, html: html, plain: plain, text: text)
        case let .review(state, html, plain):
            return card(entry, heading: text.review(state), html: html, plain: plain, text: text)
        case let .codeComments(count):
            let link = "<a href=\"\(escape(itemURL.absoluteString))\">\(escape(text.codeCommentsLink(count)))</a>"
            return event(entry, content: link, text: text)
        case let .labeled(name, color), let .unlabeled(name, color):
            guard let line = text.line(entry.kind) else { return "" }
            return event(entry, content: "\(escape(line)) \(chip(name, color))", text: text)
        case let .crossReferenced(_, _, url), let .referencedCommit(_, url):
            guard let line = text.line(entry.kind) else { return "" }
            return event(entry, content: "<a href=\"\(escape(url.absoluteString))\">\(escape(line))</a>", text: text)
        default:
            guard let line = text.line(entry.kind) else { return "" }
            return event(entry, content: escape(line), text: text)
        }
    }

    private static func card(
        _ entry: ActivityEntry, heading: String?, html: String?, plain: String?, text: ActivityText
    ) -> String {
        var head = avatar(entry)
        head += "<strong>\(escape(entry.actor ?? "ghost"))</strong>"
        if let heading { head += " <span class=\"what\">\(escape(heading))</span>" }
        if let date = entry.date { head += " <span class=\"when\">\(escape(text.date(date)))</span>" }
        var content = ""
        if let html, !html.isEmpty {
            content = html
        } else if let plain, !plain.isEmpty {
            content = "<p>\(escape(plain).replacingOccurrences(of: "\n", with: "<br>"))</p>"
        }
        let bodyPart = content.isEmpty ? "" : "<div class=\"body\">\(content)</div>"
        return "<div class=\"card\"><div class=\"head\">\(head)</div>\(bodyPart)</div>\n"
    }

    private static func event(_ entry: ActivityEntry, content: String, text: ActivityText) -> String {
        var line = avatar(entry)
        if let actor = entry.actor { line += "<strong>\(escape(actor))</strong> " }
        line += content
        if let date = entry.date { line += " <span class=\"when\">\(escape(text.date(date)))</span>" }
        return "<div class=\"event\">\(line)</div>\n"
    }

    private static func avatar(_ entry: ActivityEntry) -> String {
        guard let url = entry.avatarURL, url.scheme?.lowercased() == "https" else { return "" }
        return "<img class=\"avatar\" src=\"\(escape(url.absoluteString))\" alt=\"\"> "
    }

    private static func chip(_ name: String, _ colorHex: String?) -> String {
        guard let colorHex, colorHex.count == 6, colorHex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            return "<span class=\"chip\">\(escape(name))</span>"
        }
        let style = "--c: #\(colorHex)"
        return "<span class=\"chip tinted\" style=\"\(style)\">\(escape(name))</span>"
    }

    static func escape(_ string: String) -> String {
        var result = ""
        for character in string {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }

    private static let css = """

        .card { border: 1px solid rgba(127, 127, 127, 0.35); border-radius: 8px; margin: 0 0 12px; overflow: hidden; }
        .card .head { background: rgba(127, 127, 127, 0.12); padding: 6px 12px; font-size: 0.92em; }
        .card .body { padding: 8px 12px; }
        .card .body > :last-child { margin-bottom: 0; }
        .card.opening { border-color: rgba(127, 127, 127, 0.5); }
        .avatar { width: 18px; height: 18px; border-radius: 50%; vertical-align: text-bottom; margin-right: 4px; }
        .when, .what { color: rgba(127, 127, 127, 1); }
        .event { color: rgba(127, 127, 127, 1); font-size: 0.92em; margin: 0 0 10px 14px; padding: 2px 0 2px 12px;
          border-left: 1px solid rgba(127, 127, 127, 0.4); }
        .event strong { color: inherit; font-weight: 600; }
        .event a { color: inherit; }
        .chip { display: inline-block; border: 1px solid rgba(127, 127, 127, 0.5); border-radius: 999px;
          padding: 0 8px; font-size: 0.9em; line-height: 1.5; }
        .chip.tinted { background: color-mix(in srgb, var(--c) 28%, transparent);
          border-color: color-mix(in srgb, var(--c) 70%, transparent); color: CanvasText; }
        """
}
