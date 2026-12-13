import XCTest
@testable import TokenroomMobile

@MainActor
final class WidgetRouteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ provider: Provider, origin: CollectorKind?, source: String = "mac") -> ReadingCache.Item {
        let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 40, resetsAt: now.addingTimeInterval(86_400))
        let reading = RelayProvider(
            id: provider.rawValue,
            name: provider.displayName,
            shortName: provider.shortName,
            monogram: provider.monogram,
            tint: provider.tintHex,
            state: "live",
            message: nil,
            checkedAt: now,
            fetchedAt: now,
            plan: nil,
            primaryWindowID: window.id,
            windows: [window]
        )
        return ReadingCache.Item(provider: reading, source: source, history: [:], origin: origin)
    }

    func testPlansSignedInOnThisIPhoneOpenTheApp() {
        for provider in [Provider.openai, .grok, .cursor, .grokBot] {
            XCTAssertTrue(UsageWidgetView.opensAppToRefresh([item(provider, origin: .thisPhone)]), provider.rawValue)
        }
        XCTAssertTrue(UsageWidgetView.opensAppToRefresh([item(.cursor, origin: nil, source: MobileStore.localLabel)]))
        XCTAssertTrue(UsageWidgetView.opensAppToRefresh([item(.copilot, origin: .thisPhone), item(.grokBot, origin: .thisPhone)]))
    }

    func testOtherReadingsKeepTheInPlaceRefresh() {
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh([ReadingCache.Item]()))
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh([item(.copilot, origin: .thisPhone), item(.openrouter, origin: .thisPhone)]))
        for origin in [CollectorKind.mac, .otherPhone] {
            XCTAssertFalse(UsageWidgetView.opensAppToRefresh([item(.openai, origin: origin), item(.cursor, origin: origin)]), origin.rawValue)
        }
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh([item(.claude, origin: .thisPhone)]))
    }

    func testOnlyShownItemsDecide() {
        let entry = ReadingsEntry(date: now, items: [item(.copilot, origin: .thisPhone), item(.cursor, origin: .thisPhone)], isSample: false, checkedAt: now)
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh(entry.items.prefix(1)))
        XCTAssertTrue(UsageWidgetView.opensAppToRefresh(entry.items.prefix(2)))
    }

    func testOpenLinkTargetsUsageWithoutParameters() {
        XCTAssertEqual(DeepLink.usage.url.absoluteString, "tokenroom://usage")
        XCTAssertNil(DeepLink.usage.url.query())
    }
}
