/// The reply text typed for each item and not sent yet. It outlives the reply box, so a selection
/// change or a failed write never loses it; only a comment that went through removes it.
public struct ReplyDrafts: Sendable, Equatable {
    private var texts: [ItemKey: String] = [:]

    public init() {}

    public var isEmpty: Bool { texts.isEmpty }

    /// Empty for an item without a draft; setting empty text drops the entry.
    public subscript(key: ItemKey) -> String {
        get { texts[key] ?? "" }
        set { texts[key] = newValue.isEmpty ? nil : newValue }
    }

    /// Drops the draft after `body` was posted, unless the draft has changed since.
    public mutating func removeSent(_ body: String, for key: ItemKey) {
        if texts[key] == body { texts[key] = nil }
    }

    public mutating func removeAll(inRepos repos: Set<RepoID>) {
        texts = texts.filter { !repos.contains($0.key.repo) }
    }

    public mutating func removeAll() {
        texts = [:]
    }
}
