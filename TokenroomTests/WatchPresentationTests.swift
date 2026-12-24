import XCTest
@testable import Tokenroom

final class WatchPresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testStaleAndExpiredBalanceRowStatesStatusAndAge() {
        let balanceWindow = RelayWindow(
            id: "balance-usd",
            kind: "pool",
            title: "Balance",
            used: 0,
            resetsAt: nil,
            amount: QuotaAmount(remaining: 12.4, unit: "usd"),
            metered: false
        )
        let staleBalance = RelayProvider(
            id: Provider.deepseek.rawValue,
            name: Provider.deepseek.displayName,
            shortName: Provider.deepseek.shortName,
            monogram: Provider.deepseek.monogram,
            tint: Provider.deepseek.tintHex,
            state: "stale",
            message: "Last successful check 2d ago.",
            checkedAt: now.addingTimeInterval(-2 * 86_400),
            fetchedAt: now.addingTimeInterval(-2 * 86_400),
            plan: nil,
            primaryWindowID: balanceWindow.id,
            windows: [balanceWindow]
        )
        let staleRow = WatchStandardRowPresentation(provider: staleBalance, window: balanceWindow, date: now)
        XCTAssertEqual(staleRow.statusText, "Stale · 2d ago")
        XCTAssertFalse(staleRow.isResetText)

        var expiredBalance = staleBalance
        expiredBalance.state = "expired"
        expiredBalance.checkedAt = now.addingTimeInterval(-3 * 3_600)
        expiredBalance.fetchedAt = expiredBalance.checkedAt
        let expiredRow = WatchStandardRowPresentation(provider: expiredBalance, window: balanceWindow, date: now)
        XCTAssertEqual(expiredRow.statusText, "Expired · 3h ago")
        XCTAssertFalse(expiredRow.isResetText)

        var liveBalance = staleBalance
        liveBalance.state = "live"
        liveBalance.checkedAt = now.addingTimeInterval(-120)
        liveBalance.fetchedAt = liveBalance.checkedAt
        let liveRow = WatchStandardRowPresentation(provider: liveBalance, window: balanceWindow, date: now)
        XCTAssertNil(liveRow.statusText)
    }

    func testWatchPairedRowPromotesThirdLeadLimitWithItsResetAndNamesExtraFullLimit() throws {
        func makeWindow(_ id: String, _ title: String, _ used: Double, resetsIn: TimeInterval) -> RelayWindow {
            RelayWindow(id: id, kind: "weekly", title: title, used: used, resetsAt: now.addingTimeInterval(resetsIn), periodSec: 7 * 86_400)
        }
        let claudeThirdLead = RelayProvider(
            id: Provider.claude.rawValue,
            name: Provider.claude.displayName,
            shortName: Provider.claude.shortName,
            monogram: Provider.claude.monogram,
            tint: Provider.claude.tintHex,
            state: "live",
            message: nil,
            checkedAt: now,
            fetchedAt: now,
            plan: "Max",
            primaryWindowID: "weekly",
            windows: [
                makeWindow("weekly", "Weekly", 40, resetsIn: 5 * 86_400),
                makeWindow("limit-opus", "Opus weekly", 60, resetsIn: 5 * 86_400),
                makeWindow("limit-sonnet", "Sonnet weekly", 92, resetsIn: 2 * 86_400),
            ]
        )
        XCTAssertNil(claudeThirdLead.weeklyPair(now: now))
        let lead = try XCTUnwrap(claudeThirdLead.leadWindow(now: now))
        XCTAssertEqual(lead.id, "limit-sonnet")
        let rawTracks = try XCTUnwrap(claudeThirdLead.quotaTracks(now: now))
        let row = WatchPairedRowPresentation(provider: claudeThirdLead, window: lead, tracks: rawTracks, date: now)
        XCTAssertTrue(row.tracks.contains(lead), "The leading third limit must be promoted into the shown tracks so its number is named")
        XCTAssertEqual(row.tracks.outer.id, "weekly")
        XCTAssertEqual(row.tracks.inner.id, "limit-sonnet")
        XCTAssertEqual(row.tracks.title(for: row.tracks.inner), "Sonnet")
        XCTAssertEqual(row.headerMeta, "2d 0h")
        XCTAssertEqual(row.headerMetaAccessibilityLabel, "Sonnet weekly resets in 2d 0h")

        let allFullClaude = RelayProvider(
            id: Provider.claude.rawValue,
            name: Provider.claude.displayName,
            shortName: Provider.claude.shortName,
            monogram: Provider.claude.monogram,
            tint: Provider.claude.tintHex,
            state: "live",
            message: nil,
            checkedAt: now,
            fetchedAt: now,
            plan: "Max",
            primaryWindowID: "weekly",
            windows: [
                makeWindow("weekly", "Weekly", 100, resetsIn: 5 * 86_400),
                makeWindow("limit-opus", "Opus weekly", 100, resetsIn: 5 * 86_400),
                makeWindow("limit-sonnet", "Sonnet weekly", 100, resetsIn: 2 * 86_400),
            ]
        )
        XCTAssertNil(allFullClaude.weeklyPair(now: now))
        let fullLead = try XCTUnwrap(allFullClaude.leadWindow(now: now))
        let fullTracks = try XCTUnwrap(allFullClaude.quotaTracks(now: now))
        let fullRow = WatchPairedRowPresentation(provider: allFullClaude, window: fullLead, tracks: fullTracks, date: now)
        XCTAssertEqual(fullRow.headerMeta, "Sonnet full")
        XCTAssertEqual(fullRow.headerMetaAccessibilityLabel, "Sonnet weekly limit reached")
        XCTAssertEqual(fullRow.headerMetaTone, .critical)

        var awaitingThird = claudeThirdLead
        awaitingThird.windows[2].resetsAt = now.addingTimeInterval(-60)
        let awaitingRow = WatchPairedRowPresentation(provider: awaitingThird, window: awaitingThird.windows[2], tracks: rawTracks, date: now)
        XCTAssertEqual(awaitingRow.headerMeta, "Sonnet reset")
        XCTAssertEqual(awaitingRow.headerMetaAccessibilityLabel, "Sonnet weekly, Reset, awaiting reading")
        XCTAssertEqual(awaitingRow.headerMetaTone, .secondary)

        var staleThird = claudeThirdLead
        staleThird.windows[2].observedAt = now.addingTimeInterval(-2 * 3600)
        let staleThirdRow = WatchPairedRowPresentation(provider: staleThird, window: staleThird.windows[2], tracks: rawTracks, date: now)
        XCTAssertFalse(staleThirdRow.tracks.contains(staleThird.windows[2]))
        XCTAssertEqual(staleThirdRow.headerMeta, "Sonnet 92%")
        XCTAssertEqual(staleThirdRow.headerMetaAccessibilityLabel, "Sonnet weekly 92%")
    }

    func testWatchStandardRowAllowsLongLimitTitlesToWrapOnCompactWatch() {
        let copilot = RelayWindow(
            id: "premium_interactions",
            kind: "monthly",
            title: "Premium requests",
            used: 42,
            resetsAt: now.addingTimeInterval(8 * 86_400),
            periodSec: 30 * 86_400
        )
        XCTAssertGreaterThan(copilot.displayTitle.count, 14)
        XCTAssertGreaterThanOrEqual(WatchStandardRowPresentation.subtitleLineLimit, 2)
    }
}
