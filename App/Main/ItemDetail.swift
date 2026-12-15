import RadarixKit
import SwiftUI

/// Everything Radarix knows about one item, with ways to read its description and open it on GitHub.
struct ItemDetail: View {
    let entry: ItemEntry
    let onOpen: () -> Void
    let onShowDescription: () -> Void

    @Environment(AppModel.self) private var model

    private var showsInline: Bool { model.controller.settings.descriptionPlacement == .sidebar }

    private var item: Item { entry.record.item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                    row("Status") { Text(StatusText.label(for: item)) }
                    row("Author") { Text(verbatim: item.author.botDisplayName ?? item.author.login) }
                    if !item.labels.isEmpty {
                        row("Labels") { LabelChips(labels: item.labels, limit: nil) }
                    }
                    row("Assignees") { people(item.assignees) }
                    if item.kind == .pullRequest {
                        row("Requested reviewers") { people(item.requestedReviewers) }
                    }
                    row("Updated") { RelativeTime(date: item.updatedAt) }
                }
                Divider()
                HStack {
                    Button(showsInline ? "Open in window" : "Show description", action: onShowDescription)
                    Button("Open on GitHub", action: onOpen)
                }
                // A failure belongs to its item: another selection starts clean.
                AssignButton(key: item.key).id(item.key)
                if showsInline {
                    Divider()
                    // A fixed height: the inspector already scrolls, and a web view in a scroll
                    // view has no height of its own. The web view scrolls long text itself.
                    // `.id` gives each selection a fresh view, so no older description shows.
                    DescriptionContent(key: item.key)
                        .id(item.key)
                        .frame(height: 360)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                KindMarker(item: item)
                Text(verbatim: entry.repo.fullName)
                Text(verbatim: "#\(item.key.number)")
            }
            .foregroundStyle(.secondary)
            Text(verbatim: item.title)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
        }
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder value: () -> some View) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            value()
        }
    }

    @ViewBuilder private func people(_ logins: [String]) -> some View {
        if logins.isEmpty {
            Text("Nobody").foregroundStyle(.secondary)
        } else {
            Text(verbatim: logins.joined(separator: ", "))
        }
    }
}

/// Shown while nothing is selected.
struct NoItemSelected: View {
    var body: some View {
        ContentUnavailableView("No item selected", systemImage: "doc.text.magnifyingglass")
    }
}

#Preview("Detail") {
    ItemDetail(entry: PreviewSamples.entries[1], onOpen: {}, onShowDescription: {})
        .frame(width: 380, height: 460)
}
