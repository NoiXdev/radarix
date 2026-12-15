import Foundation

/// The list filters. Flags in one group are ORed; groups are ANDed.
public struct FilterSet: Codable, Sendable, Equatable {
    /// Attention. Both false = any attention, including seen items that are still listed.
    public var new = true, updated = true
    /// Assignment. All false = no constraint.
    public var unassigned = false, assignedToMe = false, reviewRequested = false
    /// Kind. Both false = both kinds.
    public var pullRequests = false, issues = false
    /// Labels, as lowercased names. Empty = no constraint.
    public var labels: Set<String> = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case new, updated, unassigned, assignedToMe, reviewRequested, pullRequests, issues, labels
    }

    /// Tolerant: a missing key keeps its default, so older or partial files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FilterSet()
        new = try c.decodeIfPresent(Bool.self, forKey: .new) ?? defaults.new
        updated = try c.decodeIfPresent(Bool.self, forKey: .updated) ?? defaults.updated
        unassigned = try c.decodeIfPresent(Bool.self, forKey: .unassigned) ?? defaults.unassigned
        assignedToMe = try c.decodeIfPresent(Bool.self, forKey: .assignedToMe) ?? defaults.assignedToMe
        reviewRequested = try c.decodeIfPresent(Bool.self, forKey: .reviewRequested) ?? defaults.reviewRequested
        pullRequests = try c.decodeIfPresent(Bool.self, forKey: .pullRequests) ?? defaults.pullRequests
        issues = try c.decodeIfPresent(Bool.self, forKey: .issues) ?? defaults.issues
        // Lowercased like a selection made in the app, so an entry stored any other way still matches.
        let storedLabels = try c.decodeIfPresent(Set<String>.self, forKey: .labels) ?? defaults.labels
        labels = Set(storedLabels.map { $0.lowercased() })
    }

    /// The one filter predicate: groups are ANDed, flags inside a group ORed. Callers derive the facts from their own data.
    public func matches(
        attention: Attention, kind: ItemKind, isUnassigned: Bool, isAssignedToViewer: Bool, isReviewRequestedFromViewer: Bool,
        labelNames: [String]
    ) -> Bool {
        let attentionMatch = (!new && !updated)
            || (new && attention == .new)
            || (updated && attention == .updated)

        let anyAssignment = unassigned || assignedToMe || reviewRequested
        let assignmentMatch = !anyAssignment
            || (unassigned && isUnassigned)
            || (assignedToMe && isAssignedToViewer)
            || (reviewRequested && isReviewRequestedFromViewer)

        let kindMatch = (!pullRequests && !issues)
            || (pullRequests && kind == .pullRequest)
            || (issues && kind == .issue)

        let labelMatch = labels.isEmpty || labelNames.contains { labels.contains($0.lowercased()) }

        return attentionMatch && assignmentMatch && kindMatch && labelMatch
    }
}

/// One entry of the label filter menu.
public struct LabelChoice: Sendable, Equatable, Identifiable {
    /// The lowercased name; labels match by it across repos.
    public let key: String
    public let name: String
    public let colorHex: String?
    public var id: String { key }

    public init(key: String, name: String, colorHex: String?) {
        self.key = key
        self.name = name
        self.colorHex = colorHex
    }
}

public enum BotScope: Sendable { case humans, bots, all }

public struct AttentionCounts: Sendable, Equatable {
    public var new = 0, updated = 0
    public init(new: Int = 0, updated: Int = 0) {
        self.new = new
        self.updated = updated
    }
    public var total: Int { new + updated }
}

/// The attention counts split by kind.
public struct KindCounts: Sendable, Equatable {
    public var pullRequests: AttentionCounts
    public var issues: AttentionCounts
    public init(pullRequests: AttentionCounts = AttentionCounts(), issues: AttentionCounts = AttentionCounts()) {
        self.pullRequests = pullRequests
        self.issues = issues
    }
    /// Both kinds added up.
    public var total: AttentionCounts {
        AttentionCounts(new: pullRequests.new + issues.new, updated: pullRequests.updated + issues.updated)
    }
}

public enum ItemFilter {
    /// Listed records matching the filter and bot scope, newest `updatedAt` first.
    public static func visible(_ records: [ItemRecord], filter: FilterSet, viewers: ViewerLogins, scope: BotScope) -> [ItemRecord] {
        records
            .filter { ItemStateEngine.isListed($0) && matches($0, filter, viewers: viewers) && inScope($0, scope) }
            .sorted { a, b in
                if a.item.updatedAt != b.item.updatedAt { return a.item.updatedAt > b.item.updatedAt }
                if a.item.key.repo != b.item.key.repo { return a.item.key.repo.rawValue < b.item.key.repo.rawValue }
                return a.item.key.number < b.item.key.number
            }
    }

    /// The labels the menu offers: those on the records the other filters leave, ignoring the label
    /// selection itself, plus selected labels no record has any more, so they can be cleared.
    public static func labelChoices(_ records: [ItemRecord], filter: FilterSet, viewers: ViewerLogins, scope: BotScope) -> [LabelChoice] {
        var withoutLabels = filter
        withoutLabels.labels = []
        var byKey: [String: LabelChoice] = [:]
        for record in visible(records, filter: withoutLabels, viewers: viewers, scope: scope) {
            for label in record.item.labels {
                let key = label.name.lowercased()
                if byKey[key] == nil { byKey[key] = LabelChoice(key: key, name: label.name, colorHex: label.colorHex) }
            }
        }
        for key in filter.labels where byKey[key] == nil {
            byKey[key] = LabelChoice(key: key, name: key, colorHex: nil)
        }
        return byKey.values.sorted {
            let order = $0.name.caseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
    }

    /// `.badge` shows bots in the main list; `.grouped` and `.hidden` keep them out of it.
    public static func scope(for mode: BotDisplayMode) -> BotScope {
        switch mode {
        case .badge: .all
        case .grouped, .hidden: .humans
        }
    }

    /// New and updated listed records. Bots are left out only in `.hidden` mode.
    public static func counts(_ records: [ItemRecord], bots: BotDisplayMode) -> AttentionCounts {
        kindCounts(records, bots: bots).total
    }

    /// The same records as `counts`, split into pull requests and issues.
    public static func kindCounts(_ records: [ItemRecord], bots: BotDisplayMode) -> KindCounts {
        var counts = KindCounts()
        for record in records where ItemStateEngine.isListed(record) {
            if bots == .hidden, record.item.author.isBot { continue }
            let path: WritableKeyPath<KindCounts, AttentionCounts> = record.item.kind == .pullRequest ? \.pullRequests : \.issues
            switch record.attention {
            case .new: counts[keyPath: path].new += 1
            case .updated: counts[keyPath: path].updated += 1
            case .seen: break
            }
        }
        return counts
    }

    private static func matches(_ record: ItemRecord, _ filter: FilterSet, viewers: ViewerLogins) -> Bool {
        let item = record.item
        let isViewer = { (login: String) in viewers.contains(login) }
        return filter.matches(
            attention: record.attention, kind: item.kind, isUnassigned: item.assignees.isEmpty,
            isAssignedToViewer: item.assignees.contains(where: isViewer),
            isReviewRequestedFromViewer: item.requestedReviewers.contains(where: isViewer),
            labelNames: item.labels.map(\.name))
    }

    private static func inScope(_ record: ItemRecord, _ scope: BotScope) -> Bool {
        switch scope {
        case .humans: !record.item.author.isBot
        case .bots: record.item.author.isBot
        case .all: true
        }
    }
}
