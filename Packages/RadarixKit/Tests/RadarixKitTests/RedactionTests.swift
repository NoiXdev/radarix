import Foundation
import Testing
@testable import RadarixKit

@Suite struct RedactionTests {
    private static let access = "ACCESS-SECRET"
    private static let refresh = "REFRESH-SECRET"

    private func expectRedacted(_ value: Any, sourceLocation: SourceLocation = #_sourceLocation) {
        var dumped = ""
        dump(value, to: &dumped)
        for text in [String(describing: value), String(reflecting: value), dumped, "\([value])"] {
            #expect(!text.contains(Self.access), sourceLocation: sourceLocation)
            #expect(!text.contains(Self.refresh), sourceLocation: sourceLocation)
        }
    }

    @Test func credentialIsRedacted() {
        expectRedacted(Credential(token: Self.access, kind: .oauth, refreshToken: Self.refresh, expiresAt: t0))
    }

    @Test func oauthTokenIsRedacted() {
        expectRedacted(OAuthToken(accessToken: Self.access, refreshToken: Self.refresh, expiresAt: t0))
    }

    @Test func staticTokenSourceIsRedacted() {
        expectRedacted(StaticTokenSource(Self.access))
        // The client holds one.
        expectRedacted(GitHubClient(token: Self.access))
    }

    @MainActor @Test func tokenRenewerIsRedacted() {
        expectRedacted(TokenRenewer(
            account: AccountID(rawValue: 1),
            credential: Credential(token: Self.access, kind: .oauth, refreshToken: Self.refresh),
            store: ScriptedCredentialStore(), refresh: { _ in throw CancellationError() }))
    }
}
