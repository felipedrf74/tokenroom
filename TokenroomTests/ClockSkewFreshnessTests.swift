import XCTest
@testable import Tokenroom

final class ClockSkewFreshnessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)
    private var reset: Date { now.addingTimeInterval(7200) }

    private func provider(checked: Date?) -> RelayProvider {
        let window = RelayWindow(id: "session", kind: "session", title: "Session", used: 85,
                                 resetsAt: reset, periodSec: 18_000, pace: RelayPace(runsOutAt: now.addingTimeInterval(600)))
        return RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#000000",
                             state: "live", checkedAt: checked, primaryWindowID: window.id, windows: [window])
    }

    func testJitterThroughTenMinutesKeepsTheReadingAndItsReset() {
        for offset in [0.25, 60, 600] {
            let checked = now.addingTimeInterval(offset)
            let raw = provider(checked: checked)
            XCTAssertFalse(ReadingFreshness.isFuture(checked, now: now))
            XCTAssertEqual(ReadingFreshness.tier(raw, now: now), .fresh)
            XCTAssertEqual(ReadingFreshness.present(raw, fallback: reset, now: now), raw)
            XCTAssertEqual(RelativeTime.ago(checked, now: now), "just now")
            XCTAssertEqual(RelativeTime.resets(reset, now: now), "resets in 2h 0m")
            let activity = SessionActivityState(used: 85, resetsAt: reset, isStale: false, checkedAt: checked)
            XCTAssertEqual(activity.shown(isStale: false, now: now), activity)
        }
    }

    func testReconciliationMarksAFutureSourceStaleBeforePresentation() throws {
        let future = now.addingTimeInterval(3600)
        let envelope = RelayEnvelope(producer: "mac", appVersion: "", checkedAt: future, providers: [provider(checked: future)])
        let source = ReadingCache.SourceSnapshot(.init(id: "mac", label: "Mac", envelope: envelope))
        var old = ReadingCache(savedAt: now.addingTimeInterval(-60), isSample: false, items: [])
        old.relaySnapshot = .init(checkedAt: old.savedAt, sources: [])
        var fresh = ReadingCache(savedAt: now, isSample: false, items: [])
        fresh.relaySnapshot = .init(checkedAt: now, sources: [source])
        for (lhs, rhs) in [(old, fresh), (fresh, old)] {
            let merged = try XCTUnwrap(lhs.reconcilingSourceUpdate(rhs, now: now))
            let stored = try XCTUnwrap(merged.items.first?.provider)
            XCTAssertEqual(stored.state, "stale")
            XCTAssertEqual(stored.message, ReadingFreshness.clockMessage)
            XCTAssertNil(stored.primaryWindow?.pace?.runsOutAt)
        }
    }

    func testFutureChecksAndLegacyFallbacksCannotProduceLiveReadingsOrRunOutAlerts() throws {
        let future = now.addingTimeInterval(600.01)
        XCTAssertTrue(ReadingFreshness.isFuture(future, now: now))
        XCTAssertEqual(RelativeTime.ago(future, now: now), "in the future")
        var fetched = provider(checked: nil)
        fetched.fetchedAt = future
        for raw in [provider(checked: future), fetched, provider(checked: nil)] {
            let fallback = raw.checkedAt == nil && raw.fetchedAt == nil ? future : now
            let shown = try XCTUnwrap(ReadingFreshness.present(raw, fallback: fallback, now: now))
            XCTAssertEqual(ReadingFreshness.tier(raw, now: now), .stale)
            XCTAssertEqual(ReadingFreshness.tier(shown, now: now), .stale)
            XCTAssertEqual(shown.state, "stale")
            XCTAssertTrue(shown.message?.contains("clock") == true)
            XCTAssertEqual(shown.checkedAt ?? shown.fetchedAt, future)
            let window = try XCTUnwrap(shown.primaryWindow)
            XCTAssertEqual(window.used, 85)
            XCTAssertEqual(window.resetsAt, reset)
            XCTAssertFalse(window.isAwaitingReading(at: now))
            XCTAssertNil(UsageRanking.pace(for: shown, history: nil, now: now))
            XCTAssertNil(AlertRules.runsOut(shown, window: window, preferences: .init(), now: now))
            XCTAssertEqual(ReadingFreshness.present(shown, fallback: now, now: now), shown)
        }
    }

    func testSkewPreservesExplicitFailuresAndOrdinaryAgeLimits() throws {
        var raw = provider(checked: reset)
        raw.state = "stale"
        let stale = try XCTUnwrap(ReadingFreshness.present(raw, fallback: now, now: now))
        XCTAssertEqual(ReadingFreshness.present(stale, fallback: now, now: reset)?.state, "stale")
        raw.message = "Last successful check just now."
        XCTAssertTrue(ReadingFreshness.present(raw, fallback: now, now: now)?.message?.contains("clock") == true)
        raw.message = "Couldn't reach the provider."
        XCTAssertEqual(ReadingFreshness.present(raw, fallback: now, now: now)?.message, raw.message)
        raw.state = "expired"
        XCTAssertEqual(ReadingFreshness.present(raw, fallback: now, now: now)?.state, "expired")
        let valid = provider(checked: now)
        XCTAssertTrue(try XCTUnwrap(ReadingFreshness.present(valid, fallback: now, now: now.addingTimeInterval(3600))).isLive)
        let aged = try XCTUnwrap(ReadingFreshness.present(valid, fallback: now, now: now.addingTimeInterval(3601)))
        XCTAssertEqual(aged.message, "Last successful check 1h ago.")
        XCTAssertEqual(aged.primaryWindow?.pace, valid.primaryWindow?.pace)
        XCTAssertNil(ReadingFreshness.present(valid, fallback: now, now: now.addingTimeInterval(ReadingFreshness.expiresAfter + 1)))
    }

    func testClockCatchUpAndCorrectedReadingRecoverWithoutChangingUsage() throws {
        let future = now.addingTimeInterval(1200)
        let cache = ReadingCache(savedAt: now.addingTimeInterval(-30), isSample: false,
                                 items: [.init(provider: provider(checked: future), source: "Mac")])
        let recovery = now.addingTimeInterval(600)
        XCTAssertTrue(cache.presentationBoundaries.contains(recovery))
        XCTAssertEqual(cache.presentationDates(after: now, until: reset).first, recovery)
        XCTAssertEqual(cache.staleCount(at: now), 1)
        XCTAssertEqual(cache.staleCount(at: recovery), 0)
        XCTAssertEqual(cache.presented(at: now).staleCount(at: recovery), 0)
        let corrected = provider(checked: now.addingTimeInterval(-5))
        let incoming = ReadingCache(savedAt: now, isSample: false, items: [.init(provider: corrected, source: "Mac")])
        let merged = cache.mergingUpdate(incoming, now: now)
        XCTAssertEqual(merged.presented(at: now).items.first?.provider, corrected)
        let window = try XCTUnwrap(corrected.primaryWindow)
        XCTAssertNotNil(AlertRules.runsOut(corrected, window: window, preferences: .init(), now: now))
    }

    func testLiveActivityHidesInvalidTimeUntilAnUnchangedCheckRecovers() {
        let activity = SessionActivityState(used: 85, resetsAt: reset, isStale: false, warnedRunsOut: true,
                                            checkedAt: now.addingTimeInterval(1200))
        let shown = activity.shown(isStale: false, now: now)
        XCTAssertTrue(shown.isStale)
        XCTAssertNil(shown.checkedAt)
        XCTAssertNotEqual(shown.awaitingReading, true)
        XCTAssertEqual(shown.used, 85)
        XCTAssertEqual(shown.warnedRunsOut, true)
        XCTAssertEqual(activity.shown(isStale: true, now: reset).awaitingReading, true)
        var corrected = activity
        corrected.checkedAt = now
        XCTAssertTrue(LiveActivityFreshness.needsUpdate(from: activity, to: corrected, now: now))
        XCTAssertFalse(corrected.shown(isStale: false, now: now).isStale)
    }
}
