import Foundation
import Testing
@testable import RadarixKit

@Suite struct URLSessionTransportTests {
    /// Authenticated responses are cacheable (`private, max-age=60`); a URL cache would write the
    /// request, Authorization header included, to disk and could answer a refresh with stale data.
    @Test func sessionKeepsNoURLCache() {
        let configuration = URLSessionTransport().session.configuration
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    /// Following a 307 would send the POST body, refresh token included, to any host GitHub's answer names.
    @Test func refreshTokenDoesNotFollowARedirect() async throws {
        let second = try await LocalServer(answer: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
        let first = try await LocalServer(answer: "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://localhost:\(second.port)/stolen\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer { first.stop(); second.stop() }
        let transport = LocalTransport(port: first.port, inner: URLSessionTransport(followsRedirects: false))

        await #expect(throws: DeviceFlowError.http(307)) {
            try await DeviceFlow(clientID: "c", transport: transport).refresh("ghr_old")
        }
        #expect(first.requests.count == 1)
        #expect(first.requests.first?.contains("refresh_token=ghr_old") == true)
        #expect(second.requests.isEmpty)
    }

    /// Renamed repositories answer with a redirect.
    @Test func apiTransportFollowsRedirects() async throws {
        let second = try await LocalServer(answer: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
        let first = try await LocalServer(answer: "HTTP/1.1 301 Moved Permanently\r\nLocation: http://localhost:\(second.port)/new\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer { first.stop(); second.stop() }
        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(first.port)/old")!)
        let (_, response) = try await URLSessionTransport().send(request)
        #expect(response.statusCode == 200)
        #expect(second.requests.count == 1)
    }

    @MainActor @Test func oauthRequestsNeverFollowRedirectsByDefault() throws {
        let flow = DeviceFlow(clientID: "c")
        #expect(try #require(flow.transport as? URLSessionTransport).followsRedirects == false)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let controller = RadarixController(
            store: FileStore(directory: directory), credentials: InMemoryCredentialStore(),
            makeAPI: { _, _ in StubGitHubAPI() }, oauthClientID: "c")
        #expect(try #require(controller.oauthTransport as? URLSessionTransport).followsRedirects == false)
    }
}

/// Sends every request to a local port instead of github.com.
private struct LocalTransport: HTTPTransport {
    let port: UInt16
    let inner: URLSessionTransport

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.url = URL(string: "http://127.0.0.1:\(port)/")
        return try await inner.send(request)
    }
}
