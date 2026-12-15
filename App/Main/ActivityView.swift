import RadarixKit
import SwiftUI

/// An item's activity as one page, oldest first, with the newest timeline page loaded when it
/// appears and whenever `key` or `reloads` changes. With the description shown inline, the
/// description opens the page. "Load older" adds the page before the oldest one shown.
struct ActivityView: View {
    let key: ItemKey
    /// Bumped by the host after a write, to load the newest page again.
    let reloads: Int

    @Environment(AppModel.self) private var model

    @State private var phase: Phase = .loading
    /// Bumped by "Try again" to run the load once more.
    @State private var attempt = 0
    /// A reload over a loaded page: the page stays, with a progress indicator over it.
    @State private var isReloading = false
    @State private var isLoadingOlder = false
    @State private var olderFailure: String?

    private enum Phase {
        case loading
        case loaded(Activity)
        case failed(String)
    }

    private struct Activity {
        var entries: [ActivityEntry]
        var olderPage: Int?
        var descriptionHTML: String?
        /// True once an older page was added: the page then stays at its top.
        var showsOlder = false
        /// Rendered once per load: relative dates change with time, and a new page reloads the web view.
        var html = ""

        mutating func render(itemURL: URL) {
            html = ActivityPageRenderer.html(
                entries: entries, descriptionHTML: descriptionHTML, itemURL: itemURL, text: .localized)
        }
    }

    /// Identifies one load. A new selection, a reload or a retry cancels the load before it.
    private struct LoadID: Equatable {
        let key: ItemKey
        let reloads: Int
        let attempt: Int
        let showsDescription: Bool
    }

    private var showsDescription: Bool { model.controller.settings.descriptionPlacement == .sidebar }

    private var entry: ItemEntry? {
        guard let state = model.controller.repos[key.repo], let record = state.records[key.number] else { return nil }
        return ItemEntry(record: record, repo: state.repo)
    }

    var body: some View {
        Group {
            if let entry {
                switch phase {
                case .loading:
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let activity):
                    page(activity, entry: entry)
                        .overlay(alignment: .topTrailing) {
                            if isReloading {
                                ProgressView().controlSize(.small).padding(8)
                            }
                        }
                case .failed(let reason):
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                            Text(verbatim: reason)
                        }
                        Button("Try again") { attempt += 1 }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: LoadID(key: key, reloads: reloads, attempt: attempt, showsDescription: showsDescription)) {
            await load()
        }
    }

    private func page(_ activity: Activity, entry: ItemEntry) -> some View {
        VStack(spacing: 0) {
            if let olderPage = activity.olderPage {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Button("Load older") {
                            Task { await loadOlder(olderPage) }
                        }
                        .disabled(isLoadingOlder)
                        if isLoadingOlder {
                            ProgressView().controlSize(.small)
                        }
                    }
                    if let olderFailure {
                        Text(verbatim: olderFailure)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8)
                Divider()
            }
            DescriptionWebView(
                html: activity.html,
                baseURL: DescriptionPage.baseURL(for: entry.repo),
                itemURL: entry.record.item.url,
                scrollsToEndOnLoad: !activity.showsOlder
            )
        }
    }

    private func load() async {
        guard let itemURL = entry?.record.item.url else { return }
        // A reload keeps the page it replaces until the new one is in.
        if case .loaded = phase {
            isReloading = true
        } else {
            phase = .loading
        }
        olderFailure = nil
        let controller = model.controller
        let key = key
        let withDescription = showsDescription
        do {
            async let description = withDescription ? controller.renderedDescription(of: key) : nil
            let newest = try await controller.activity(of: key, page: nil)
            let descriptionHTML = try await description
            // A result for a selection that has since changed must not overwrite the new phase.
            guard !Task.isCancelled else { return }
            var activity = Activity(entries: newest.entries, olderPage: newest.olderPage, descriptionHTML: descriptionHTML)
            activity.render(itemURL: itemURL)
            isReloading = false
            phase = .loaded(activity)
        } catch {
            // Cancelled when the selection changes or the view goes away; a cancelled request
            // can arrive as a network error.
            guard !Task.isCancelled else { return }
            isReloading = false
            phase = .failed(AppModel.message(for: error))
        }
    }

    private func loadOlder(_ page: Int) async {
        guard !isLoadingOlder else { return }
        isLoadingOlder = true
        olderFailure = nil
        defer { isLoadingOlder = false }
        do {
            let older = try await model.controller.activity(of: key, page: page)
            // A reload while this ran has replaced the page it was meant for.
            guard case .loaded(var activity) = phase, activity.olderPage == page,
                  let itemURL = entry?.record.item.url
            else { return }
            activity.entries = older.entries + activity.entries
            activity.olderPage = older.olderPage
            activity.showsOlder = true
            activity.render(itemURL: itemURL)
            phase = .loaded(activity)
        } catch {
            olderFailure = AppModel.message(for: error)
        }
    }
}

extension ActivityText {
    /// The activity page's words in the app's language.
    static var localized: ActivityText {
        ActivityText(
            line: { kind in
                switch kind {
                // Drawn by the renderer as cards or a link of their own.
                case .comment, .review, .codeComments:
                    nil
                case .commits(let count):
                    String(localized: "pushed \(count) commits")
                // The renderer adds the label as a chip after the line.
                case .labeled:
                    String(localized: "added label")
                case .unlabeled:
                    String(localized: "removed label")
                case .assigned(let login):
                    String(localized: "assigned \(login)")
                case .unassigned(let login):
                    String(localized: "unassigned \(login)")
                case .closed(let reason):
                    reason == "not_planned"
                        ? String(localized: "closed this as not planned") : String(localized: "closed this")
                case .reopened:
                    String(localized: "reopened this")
                case .merged:
                    String(localized: "merged this")
                case .renamed(let from, let to):
                    String(localized: "changed the title from \(from) to \(to)")
                case .reviewRequested(let login):
                    String(localized: "requested a review from \(login)")
                case .reviewRequestRemoved(let login):
                    String(localized: "removed the review request for \(login)")
                case .crossReferenced(let title, let number, _):
                    String(localized: "mentioned this in \(title) #\(number)")
                case .referencedCommit(let sha, _):
                    String(localized: "referenced this in commit \(String(sha.prefix(7)))")
                case .readyForReview:
                    String(localized: "marked this ready for review")
                case .convertedToDraft:
                    String(localized: "converted this to a draft")
                case .locked:
                    String(localized: "locked the conversation")
                case .unlocked:
                    String(localized: "unlocked the conversation")
                }
            },
            review: { state in
                switch state {
                case "approved": String(localized: "approved")
                case "changes_requested": String(localized: "requested changes")
                case "dismissed": String(localized: "dismissed a review")
                default: String(localized: "reviewed")
                }
            },
            // As `RelativeTime` shows it, fixed at render time.
            date: { $0.formatted(.relative(presentation: .named)) },
            codeCommentsLink: { String(localized: "commented on code (\($0))") }
        )
    }
}
