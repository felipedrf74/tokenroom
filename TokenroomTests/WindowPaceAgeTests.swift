import XCTest
@testable import Tokenroom

final class WindowPaceAgeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private var mixed: RelayProvider {
        let week = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 65,
                               resetsAt: now.addingTimeInterval(4 * 86_400),
                               pace: RelayPace(runsOutAt: now.addingTimeInterval(600)),
                               observedAt: now.addingTimeInterval(-3601))
        let session = RelayWindow(id: "session", kind: "session", title: "Session", used: 45,
                                  resetsAt: now.addingTimeInterval(3 * 3600),
                                  pace: RelayPace(runsOutAt: now.addingTimeInterval(5400)), observedAt: now)
        return RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#000000",
                             state: "live", checkedAt: now, primaryWindowID: week.id, windows: [week, session])
    }

    func testAnOldFullQuotaDoesNotOverrideAFreshSibling() {
        for staleIndex in [0, 1] {
            var reading = mixed
            let current = 1 - staleIndex
            reading.windows[current].observedAt = now
            reading.windows[current].used = 25
            reading.windows[current].pace = RelayPace(runsOutAt: nil)
            reading.windows[staleIndex].used = 100
            reading.windows[staleIndex].observedAt = now.addingTimeInterval(-3600)
            XCTAssertEqual(reading.leadWindow(now: now), reading.windows[staleIndex])
            for offset in [-3601.0, 601.0] {
                reading.windows[staleIndex].observedAt = now.addingTimeInterval(offset)
                let fresh = reading.windows[current]
                XCTAssertEqual(reading.leadWindow(now: now), fresh)
                XCTAssertEqual(UsageTiles.tile(for: reading, now: now).ring, fresh)
                XCTAssertNil(reading.secondWindow(lead: fresh, now: now))
                XCTAssertNil(UsageRanking.limitWarning(for: reading, now: now))
                XCTAssertNil(ReadingText.attention(reading, now: now))
                XCTAssertTrue(UsageTiles.closeWindows(in: reading, paces: [nil, nil], now: now).isEmpty)
                var other = reading
                other.id = "openai"
                other.windows = [fresh]
                other.windows[0].used = 60
                let sorted = UsageRanking.sorted([reading, other], provider: { $0 }, now: now, pace: { _ in nil })
                XCTAssertEqual(sorted.first?.id, other.id)
            }
        }
    }

    func testFutureSessionMeasurementCannotTriggerThresholdOrRunOutAlerts() throws {
        var before = mixed
        before.windows[1].used = 79
        var next = before
        next.windows[1].used = 81
        let date = now.addingTimeInterval(1200)
        next.windows[1].observedAt = date
        let session = next.windows[1]
        XCTAssertEqual(next.effectiveCheckedAt(for: session), date)
        XCTAssertTrue(next.isIndividuallyStale(session, now: now))
        let live = RelayLive(served: ["phone": now], until: now.addingTimeInterval(60), checks: ["claude": "partial"])
        XCTAssertEqual(live.note(for: next, viewer: "phone", request: now, now: now), "Mac answered · check device clocks")
        XCTAssertNil(UsageRanking.pace(for: session, in: next, history: nil, now: now))
        XCTAssertTrue(AlertRules.alerts(previous: before, current: next, preferences: .init(), now: now).isEmpty)
        var ledger = AlertLedger()
        ledger.process([before], preferences: .init(), now: now)
        XCTAssertTrue(ledger.process([next], preferences: .init(), now: now).isEmpty)
        next.windows[1].observedAt = now
        XCTAssertTrue(ledger.process([next], preferences: .init(), now: now).contains { $0.kind == .threshold && $0.level == 80 })
    }

    func testFreshSessionDoesNotRenewTheWeeklyRunOut() throws {
        let provider = mixed
        let item = ReadingCache.Item(provider: provider, source: "Mac")
        let session = provider.windows[1]
        XCTAssertNil(UsageRanking.pace(for: provider, history: nil, now: now))
        XCTAssertNil(item.pace(for: provider.windows[0], now: now))
        let pace = try XCTUnwrap(item.pace(for: session, now: now))
        XCTAssertEqual(pace.runsOutAt, session.pace?.runsOutAt)
        XCTAssertEqual(ReadingAssembler.pace(for: item, now: now), pace)
        XCTAssertEqual(provider.leadWindow(now: now), session)
    }

    func testStaleRunOutCannotWinAssemblyOrCacheRanking() {
        var other = mixed
        other.id = "openai"
        other.windows = [other.windows[0]]
        other.windows[0].observedAt = now
        other.windows[0].used = 35
        let envelope = RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: now, providers: [mixed, other])
        let source = RelayMerge.Source(id: "mac", label: "Mac", envelope: envelope)
        let items = ReadingAssembler.assemble(sources: [source], histories: [:], now: now).connected
        XCTAssertEqual(items.map(\.id), [other.id, mixed.id])
        let cache = ReadingCache(savedAt: now, isSample: false, items: items)
        XCTAssertEqual(cache.presented(at: now).items.map(\.id), [other.id, mixed.id])
    }

    func testAgeBoundaryFallbackAndUndatedPace() {
        var provider = mixed
        provider.windows[0].pace = nil
        provider.windows[0].observedAt = now.addingTimeInterval(-3600)
        XCTAssertNotNil(UsageRanking.pace(for: provider, history: nil, now: now))
        XCTAssertNil(UsageRanking.pace(for: provider, history: nil, now: now.addingTimeInterval(1)))
        provider.windows[0].observedAt = nil
        provider.checkedAt = nil
        provider.fetchedAt = now.addingTimeInterval(-3601)
        let presented = ReadingFreshness.present(provider, fallback: now, now: now)
        XCTAssertEqual(presented?.state, "stale")
        provider.fetchedAt = nil
        XCTAssertNotNil(UsageRanking.pace(for: provider, history: nil, now: now))
    }

    func testWholeProviderStalenessKeepsTheLabeledProjection() {
        var provider = mixed
        provider.state = "stale"
        provider.checkedAt = now.addingTimeInterval(-3601)
        XCTAssertEqual(UsageRanking.pace(for: provider, history: nil, now: now)?.isProjected, true)
    }

    func testSpendForecastUsesTheWindowsOwnCheck() {
        let item = ReadingCache.Item(provider: mixed, source: "Mac")
        var spend = RelayWindow(id: "spend", kind: "monthly", title: "Spend", used: 0,
                                resetsAt: now.addingTimeInterval(18_000), startsAt: now.addingTimeInterval(-18_000),
                                amount: QuotaAmount(used: 100, unit: "usd"), metered: false,
                                observedAt: now.addingTimeInterval(-3601))
        XCTAssertNil(item.forecast(for: spend, now: now))
        spend.observedAt = now.addingTimeInterval(-3600)
        XCTAssertEqual(item.forecast(for: spend, now: now), Forecast.projectionText(250, unit: "usd", budget: nil))
    }
}
