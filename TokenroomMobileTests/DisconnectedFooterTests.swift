import XCTest
@testable import TokenroomMobile

@MainActor
final class DisconnectedFooterTests: XCTestCase {
    private func reading(_ provider: Provider, _ status: ProviderStatus, origin: CollectorKind = .thisPhone) -> MobileStore.Reading {
        let relay = RelayProvider(provider: provider, status: status, checkedAt: nil)
        XCTAssertTrue(relay.isDisconnected)
        return MobileStore.Reading(.init(provider: relay, source: origin.phrase, origin: origin))
    }

    private func footer(_ readings: [MobileStore.Reading], saved: [Provider]) -> String {
        UsageView.disconnectedFooter(for: readings, sessionProviders: saved) {
            PhoneConnect.action(for: $0, sources: [])
        }
    }

    func testFirstCodexCheckReturning503OffersRetryWithoutAnotherSignIn() throws {
        let error = try XCTUnwrap(TokenroomHTTP.mapStatus(503, provider: .openai))
        let status = ProviderStatus.failure(error, previous: .loading, lastChecked: nil, now: .now)
        let text = footer([reading(.openai, status)], saved: [.openai])
        XCTAssertEqual(text, "Try refreshing OpenAI later.")
    }

    func testMixedFailuresNameWhichPlanToRefreshAndWhichToSignInTo() {
        let text = footer([
            reading(.cursor, .expired(PhoneSessionClient.needsSignIn, cached: nil)),
            reading(.openai, .unreachable(cached: nil)),
            reading(.openrouter, .signedOut("Check the key.")),
            reading(.claude, .signedOut("Check the Mac."), origin: .mac)
        ], saved: [.openai, .cursor])
        XCTAssertTrue(text.contains("Try refreshing OpenAI later."))
        XCTAssertTrue(text.contains("Sign in to Cursor in Settings › Plans."))
        XCTAssertTrue(text.contains("OpenRouter") && text.contains("Settings › API keys"))
        XCTAssertTrue(text.contains("Claude") && text.contains("Tokenroom on a Mac"))
    }

    func testUnreadableResponseDoesNotSendASavedSessionBackToPlans() {
        let text = footer([reading(.cursor, .unreadable(cached: nil))], saved: [.cursor])
        XCTAssertEqual(text, "Try refreshing Cursor later.")
    }

    func testOutagesAlongsideAKeyProblemDoNotAddSignInAdvice() {
        let text = footer([
            reading(.openai, .unreachable(cached: nil)),
            reading(.cursor, .unreachable(cached: nil)),
            reading(.openrouter, .signedOut("Check the key."))
        ], saved: [.openai, .cursor])
        XCTAssertTrue(text.contains("OpenAI") && text.contains("Cursor"))
        XCTAssertTrue(text.contains("Settings › API keys"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("sign in"))
        XCTAssertFalse(text.contains("Settings › Plans"))
    }

    func testRejectedAndExpiredSessionsStillOfferSignIn() {
        let hint = PhoneSessionClient.needsSignIn
        for status in [ProviderStatus.signedOut(hint), .expired(hint, cached: nil)] {
            XCTAssertEqual(footer([reading(.openai, status)], saved: [.openai]), "Sign in to these in Settings › Plans.")
        }
    }
}
