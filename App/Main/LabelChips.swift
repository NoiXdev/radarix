import RadarixKit
import struct RadarixKit.Label
import SwiftUI

/// GitHub labels as tinted capsules. With a `limit`, the rest shows as "+N".
struct LabelChips: View {
    /// The scoped import above makes `Label` the GitHub label, not SwiftUI's view.
    let labels: [Label]
    let limit: Int?

    private var shown: [Label] {
        guard let limit else { return labels }
        return Array(labels.prefix(limit))
    }

    private var hiddenCount: Int { labels.count - shown.count }

    var body: some View {
        if limit == nil {
            // Wraps by falling back to a vertical stack when a single line does not fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { chips }
                VStack(alignment: .leading, spacing: 4) { chips }
            }
        } else {
            HStack(spacing: 4) { chips }
        }
    }

    @ViewBuilder private var chips: some View {
        ForEach(shown, id: \.name) { label in
            let color = label.colorHex.flatMap { Color(hex: $0) } ?? .secondary
            Text(verbatim: label.name)
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(color.opacity(0.25), in: Capsule())
                .overlay(Capsule().strokeBorder(color.opacity(0.6)))
        }
        if hiddenCount > 0 {
            Text("+\(hiddenCount)")
                .font(.caption)
        }
    }
}

extension Color {
    /// A six-digit hex value as GitHub sends it, without `#`.
    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

#Preview("Label chips") {
    VStack(alignment: .leading, spacing: 8) {
        LabelChips(labels: PreviewSamples.entries[1].record.item.labels, limit: nil)
        LabelChips(
            labels: ["bug", "ui", "docs", "help wanted", "good first issue"].map { Label(name: $0, colorHex: "a2eeef") },
            limit: 3)
    }
    .padding()
}
