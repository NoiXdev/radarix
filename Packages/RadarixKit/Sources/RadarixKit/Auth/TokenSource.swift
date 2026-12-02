/// Where `GitHubClient` gets the token of each request.
public protocol TokenSource: Sendable {
    /// The token to send now.
    func token() async throws -> String
    /// A token to use instead of `rejected`, which GitHub answered with 401; nil when there is
    /// nothing to renew with.
    func renew(rejected: String) async throws -> String?
}

/// A token that never changes, for example a personal access token. Its descriptions and mirror are redacted.
public struct StaticTokenSource: TokenSource {
    private let value: String

    public init(_ token: String) { value = token }

    public func token() async throws -> String { value }
    public func renew(rejected: String) async throws -> String? { nil }
}

extension StaticTokenSource: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "StaticTokenSource(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
