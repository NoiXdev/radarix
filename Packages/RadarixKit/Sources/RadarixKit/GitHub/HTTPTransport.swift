import Foundation

/// Abstraction over the network so the client can be tested without it.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    /// Ephemeral and without a URL cache: GitHub marks authenticated responses cacheable, and a
    /// cache would write each request, Authorization header included, to disk. ETags are the
    /// only caching (in `GitHubClient`).
    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    let session: URLSession

    let followsRedirects: Bool

    /// Without `followsRedirects`, a redirect comes back as the response. Use that for requests
    /// with a secret in the body: a 307 or 308 would send the body on to any host.
    public init(followsRedirects: Bool = true) {
        session = Self.sharedSession
        self.followsRedirects = followsRedirects
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: followsRedirects ? nil : RedirectRefuser())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
