import RadarixKit
import SwiftUI

/// Filter chips: attention, assignment, kind and labels, plus Bots while bots form their own group.
struct FilterBar: View {
    @Binding var filter: FilterSet
    let labelChoices: [LabelChoice]
    @Binding var showsBots: Bool
    let offersBotsChip: Bool

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                Toggle("New", isOn: $filter.new)
                Toggle("Updated", isOn: $filter.updated)
                separator
                Toggle("Unassigned", isOn: $filter.unassigned)
                Toggle("Assigned to me", isOn: $filter.assignedToMe)
                Toggle("Review requested", isOn: $filter.reviewRequested)
                separator
                Toggle("Pull requests", isOn: $filter.pullRequests)
                Toggle("Issues", isOn: $filter.issues)
                separator
                labelsMenu
                if offersBotsChip {
                    separator
                    Toggle(isOn: $showsBots) {
                        Label("Bots", systemImage: "gearshape.2")
                    }
                    .help("Show only items created by bots")
                }
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.never)
    }

    private var labelsMenu: some View {
        Menu {
            ForEach(labelChoices) { choice in
                Toggle(isOn: selection(of: choice)) {
                    Label {
                        Text(verbatim: choice.name)
                    } icon: {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(choice.colorHex.flatMap { Color(hex: $0) } ?? .secondary)
                    }
                }
            }
            Divider()
            Button("Show all") { filter.labels = [] }
                .disabled(filter.labels.isEmpty)
        } label: {
            menuTitle
        }
        .menuStyle(.button)
        .fixedSize()
    }

    private var menuTitle: Text {
        let chosen = labelChoices.filter { filter.labels.contains($0.key) }
        switch chosen.count {
        case 0: return Text("Labels")
        case 1, 2: return Text(verbatim: chosen.map(\.name).joined(separator: ", "))
        default: return Text("\(chosen.count) labels")
        }
    }

    private func selection(of choice: LabelChoice) -> Binding<Bool> {
        Binding(
            get: { filter.labels.contains(choice.key) },
            set: { isOn in
                if isOn { filter.labels.insert(choice.key) } else { filter.labels.remove(choice.key) }
            }
        )
    }

    private var separator: some View {
        Divider().frame(height: 14)
    }
}

#Preview("Filter bar") {
    @Previewable @State var filter = FilterSet()
    @Previewable @State var showsBots = false
    FilterBar(filter: $filter, labelChoices: [], showsBots: $showsBots, offersBotsChip: true)
        .frame(width: 720)
}
