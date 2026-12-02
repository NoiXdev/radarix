import Foundation
import Testing
@testable import RadarixKit

private actor SleepRecorder {
    private(set) var values: [TimeInterval] = []
    func record(_ value: TimeInterval) { values.append(value) }
}

private let codeURL = "https://github.com/login/device/code"
private let tokenURL = "https://github.com/login/oauth/access_token"
private let fixedNow = Date(timeIntervalSince1970: 1_000_000)

private func makeFlow(
    clientID: String = "client123",
    transport: StubTransport,
    recorder: SleepRecorder = SleepRecorder(),
    now: @escaping @Sendable () -> Date = { fixedNow }
) -> DeviceFlow {
    DeviceFlow(clientID: clientID, transport: transport, sleep: { await recorder.record($0) }, now: now)
}

private func code(interval: TimeInterval = 5, expiresIn: TimeInterval = 900) -> DeviceCode {
    DeviceCode(
        userCode: "ABCD-1234",
        verificationURI: URL(string: "https://github.com/login/device")!,
        deviceCode: "dev123",
        interval: interval,
        expiresAt: fixedNow.addingTimeInterval(expiresIn)
    )
}

@Suite struct DeviceFlowTests {
    @Test func startMapsErrorBodyToDeviceFlowError() async throws {
        for (body, expected) in [
            ("device_flow_disabled", DeviceFlowError.disabled),
            ("incorrect_client_credentials", .badClientID),
            ("unauthorized_client", .badClientID),
            ("something_else", .http(200)),
        ] {
            let stub = StubTransport()
            await stub.enqueue(codeURL, status: 200, body: "{\"error\":\"\(body)\"}")
            await #expect(throws: expected) { try await makeFlow(transport: stub).start() }
        }
    }

    @Test func startMalformedBodyThrowsHTTP() async throws {
        let stub = StubTransport()
        await stub.enqueue(codeURL, status: 200, body: "not json")
        await #expect(throws: DeviceFlowError.http(200)) { try await makeFlow(transport: stub).start() }
    }

    @Test func waitForTokenMalformedBodyThrowsHTTP() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: "<html>nope</html>")
        await #expect(throws: DeviceFlowError.http(200)) { try await makeFlow(transport: stub).waitForToken(code()) }
    }

    @Test func waitForTokenMapsConfigurationErrors() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: "{\"error\":\"device_flow_disabled\"}")
        await #expect(throws: DeviceFlowError.disabled) { try await makeFlow(transport: stub).waitForToken(code()) }
    }

    @Test func startPostsClientIDAndScopes() async throws {
        let stub = StubTransport()
        await stub.enqueue(codeURL, status: 200, body: """
        {"device_code":"dev123","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","expires_in":900,"interval":7}
        """)
        let result = try await makeFlow(transport: stub).start()

        #expect(result.userCode == "ABCD-1234")
        #expect(result.deviceCode == "dev123")
        #expect(result.interval == 7)
        #expect(result.verificationURI.absoluteString == "https://github.com/login/device")
        #expect(result.expiresAt == fixedNow.addingTimeInterval(900))

        let request = try #require(await stub.sent.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == codeURL)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body == "client_id=client123&scope=repo%20read%3Aorg")
    }

    @Test func startDefaultsIntervalToFive() async throws {
        let stub = StubTransport()
        await stub.enqueue(codeURL, status: 200, body: """
        {"device_code":"d","user_code":"U","verification_uri":"https://github.com/login/device","expires_in":60}
        """)
        #expect(try await makeFlow(transport: stub).start().interval == 5)
    }

    @Test func emptyClientIDIsNotConfigured() async throws {
        let stub = StubTransport()
        await #expect(throws: DeviceFlowError.notConfigured) {
            try await makeFlow(clientID: "", transport: stub).start()
        }
        #expect(await stub.sent.isEmpty)
    }

    @Test func startNon200ThrowsHTTP() async throws {
        let stub = StubTransport()
        await stub.enqueue(codeURL, status: 500)
        await #expect(throws: DeviceFlowError.http(500)) {
            try await makeFlow(transport: stub).start()
        }
    }

    @Test func pollsUntilTokenHonoringSlowDown() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"error":"slow_down"}"#)
        await stub.enqueue(tokenURL, status: 200, body: #"{"access_token":"gho_abc","token_type":"bearer"}"#)
        let recorder = SleepRecorder()
        let token = try await makeFlow(transport: stub, recorder: recorder).waitForToken(code())

        #expect(token.accessToken == "gho_abc")
        #expect(await recorder.values == [5, 10])

        let request = try #require(await stub.sent.first)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body == "client_id=client123&device_code=dev123&grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code")
    }

    @Test func slowDownUsesResponseIntervalWhenGiven() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"error":"slow_down","interval":20}"#)
        await stub.enqueue(tokenURL, status: 200, body: #"{"access_token":"t"}"#)
        let recorder = SleepRecorder()
        _ = try await makeFlow(transport: stub, recorder: recorder).waitForToken(code())
        #expect(await recorder.values == [5, 20])
    }

    @Test func pendingKeepsInterval() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"error":"authorization_pending"}"#)
        await stub.enqueue(tokenURL, status: 200, body: #"{"error":"authorization_pending"}"#)
        await stub.enqueue(tokenURL, status: 200, body: #"{"access_token":"t"}"#)
        let recorder = SleepRecorder()
        _ = try await makeFlow(transport: stub, recorder: recorder).waitForToken(code())
        #expect(await recorder.values == [5, 5, 5])
    }

    @Test func expiredTokenThrowsExpired() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"error":"expired_token"}"#)
        await #expect(throws: DeviceFlowError.expired) {
            try await makeFlow(transport: stub).waitForToken(code())
        }
    }

    @Test func passedDeadlineThrowsExpiredWithoutPolling() async throws {
        let stub = StubTransport()
        await #expect(throws: DeviceFlowError.expired) {
            try await makeFlow(transport: stub).waitForToken(code(expiresIn: 0))
        }
        #expect(await stub.sent.isEmpty)
    }

    @Test func accessDeniedThrowsDenied() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"error":"access_denied"}"#)
        await #expect(throws: DeviceFlowError.denied) {
            try await makeFlow(transport: stub).waitForToken(code())
        }
    }

    @Test func unknownErrorThrowsHTTP() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"error":"unsupported_grant_type"}"#)
        await #expect(throws: DeviceFlowError.http(200)) {
            try await makeFlow(transport: stub).waitForToken(code())
        }
    }

    @Test func non200ThrowsHTTP() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 503)
        await #expect(throws: DeviceFlowError.http(503)) {
            try await makeFlow(transport: stub).waitForToken(code())
        }
    }

    @Test func cancellationFromSleepPropagates() async throws {
        let stub = StubTransport()
        let flow = DeviceFlow(clientID: "c", transport: stub, sleep: { _ in throw CancellationError() }, now: { fixedNow })
        await #expect(throws: CancellationError.self) {
            try await flow.waitForToken(code())
        }
    }

    @Test func tokenAnswerKeepsRefreshToken() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"access_token":"ghu_a","refresh_token":"ghr_r","expires_in":28800,"refresh_token_expires_in":15897600,"token_type":"bearer"}"#)
        let token = try await makeFlow(transport: stub).waitForToken(code())
        #expect(token == OAuthToken(
            accessToken: "ghu_a", refreshToken: "ghr_r",
            expiresAt: fixedNow.addingTimeInterval(28800),
            refreshTokenExpiresAt: fixedNow.addingTimeInterval(15_897_600)))
        #expect(token.credential == Credential(
            token: "ghu_a", kind: .oauth, refreshToken: "ghr_r",
            expiresAt: token.expiresAt, refreshTokenExpiresAt: token.refreshTokenExpiresAt))
    }

    @Test func tokenAnswerWithoutExpiry() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"access_token":"gho_abc","token_type":"bearer"}"#)
        let token = try await makeFlow(transport: stub).waitForToken(code())
        #expect(token.refreshToken == nil)
        #expect(token.expiresAt == nil)
        #expect(token.refreshTokenExpiresAt == nil)
    }

    @Test func refreshSendsOnlyTheDocumentedFields() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 200, body: #"{"access_token":"ghu_new","refresh_token":"ghr_new","expires_in":28800,"refresh_token_expires_in":15897600}"#)
        let token = try await makeFlow(transport: stub).refresh("ghr_old")
        #expect(token.accessToken == "ghu_new")
        #expect(token.refreshToken == "ghr_new")
        #expect(token.expiresAt == fixedNow.addingTimeInterval(28800))

        let request = try #require(await stub.sent.first)
        #expect(request.url?.absoluteString == tokenURL)
        #expect(request.httpMethod == "POST")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(Set(body.split(separator: "&").map(String.init)) == [
            "client_id=client123", "grant_type=refresh_token", "refresh_token=ghr_old",
        ])
    }

    @Test func rejectedRefreshCarriesTheCode() async throws {
        for status in [200, 400] {
            let stub = StubTransport()
            await stub.enqueue(tokenURL, status: status, body: #"{"error":"bad_refresh_token"}"#)
            await #expect(throws: DeviceFlowError.refreshRejected("bad_refresh_token")) {
                try await makeFlow(transport: stub).refresh("ghr_old")
            }
        }
    }

    @Test func serverErrorOnRefreshIsNotARejection() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, status: 502, body: "<html>bad gateway</html>")
        await #expect(throws: DeviceFlowError.http(502)) { try await makeFlow(transport: stub).refresh("ghr_old") }
    }

    @Test func serverErrorWithAnErrorFieldIsNotARejection() async throws {
        for status in [429, 500, 503] {
            let stub = StubTransport()
            await stub.enqueue(tokenURL, status: status, body: #"{"error":"bad_refresh_token"}"#)
            await #expect(throws: DeviceFlowError.http(status)) { try await makeFlow(transport: stub).refresh("ghr_old") }
        }
    }

    @Test func refreshPassesTransportErrorsThrough() async throws {
        let stub = StubTransport()
        await stub.enqueue(tokenURL, failure: URLError(.notConnectedToInternet))
        await #expect(throws: URLError(.notConnectedToInternet)) { try await makeFlow(transport: stub).refresh("ghr_old") }
    }
}
