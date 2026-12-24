import CloudKit
import XCTest
@testable import Tokenroom

final class WidgetFreshnessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func cache(checked: Date, used: Double = 42) -> ReadingCache {
        let provider = RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757",
            state: "live", checkedAt: checked, primaryWindowID: "weekly",
            windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: now.addingTimeInterval(7 * 86_400))])
        return ReadingCache(savedAt: checked, isSample: false, items: [.init(provider: provider, source: "Mac")])
    }

    func testReconfirmedChecksRenewTheTimelineAt45Minutes() {
        let initial = cache(checked: now)
        let baseline = WidgetReloadSchedule.Baseline(cache: initial, at: now)
        for minute in [44, 45] {
            let date = now.addingTimeInterval(Double(minute) * 60)
            XCTAssertEqual(WidgetReloadSchedule.needsReload(cache(checked: date), since: baseline, at: date,
                background: true, reloads: 0), minute == 45)
        }
        let date = now.addingTimeInterval(45 * 60)
        var current = cache(checked: date)
        var abandoned = initial.items[0]
        abandoned.provider.id = "openai"
        abandoned.provider.checkedAt = now.addingTimeInterval(-2 * 3600)
        abandoned.provider.state = "stale"
        var previous = initial
        previous.items.append(abandoned)
        current.items.append(abandoned)
        XCTAssertTrue(WidgetReloadSchedule.needsReload(current, since: .init(cache: previous, at: now), at: date,
            background: true, reloads: 0), "An abandoned provider cannot pin the freshness of every widget")
        XCTAssertFalse(WidgetReloadSchedule.needsReload(current, since: .init(cache: previous, at: now), at: date,
            background: true, reloads: 32), "Freshness-only requests respect the daily allowance")
    }

    func testStaleToLiveRecoveryReloadsWidgetsOnABusyDayEvenWithUnchangedNumbers() {
        let checked = now.addingTimeInterval(-55 * 60)
        let baseline = WidgetReloadSchedule.Baseline(cache: cache(checked: checked, used: 50), at: now)
        let stillLiveAt = now.addingTimeInterval(4 * 60)
        XCTAssertFalse(
            WidgetReloadSchedule.needsReload(
                cache(checked: stillLiveAt, used: 50),
                since: baseline,
                at: stillLiveAt,
                background: true,
                reloads: WidgetSchedule.busyAllowance
            ),
            "An unchanged check before the reading goes stale stays quiet on a busy day"
        )
        var recoveredCount = 0
        for step in 0..<5 {
            let baseTime = now.addingTimeInterval(Double(step) * 2 * 3600)
            let staleBaseline = WidgetReloadSchedule.Baseline(
                cache: cache(checked: baseTime.addingTimeInterval(-55 * 60), used: 50),
                at: baseTime
            )
            let recoveryAt = baseTime.addingTimeInterval(6 * 60)
            if WidgetReloadSchedule.needsReload(
                cache(checked: recoveryAt, used: 50),
                since: staleBaseline,
                at: recoveryAt,
                background: true,
                reloads: WidgetSchedule.busyAllowance + step
            ) {
                recoveredCount += 1
            }
        }
        XCTAssertEqual(recoveredCount, 5, "Every stale-to-live recovery must reload widgets even at or past the busy allowance")
    }

    func testFastCollectorClockAndRelaunchDoNotLoseTheReloadBaseline() throws {
        let suite = "tokenroom.tests.widget-freshness.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        WidgetReloadSchedule.record(cache(checked: now.addingTimeInterval(360)), at: now, in: defaults)
        let reloadedDefaults = UserDefaults(suiteName: suite)!
        let baseline = try XCTUnwrap(WidgetReloadSchedule.load(from: reloadedDefaults))
        let date = now.addingTimeInterval(45 * 60)
        XCTAssertTrue(WidgetReloadSchedule.needsReload(cache(checked: date.addingTimeInterval(360)), since: baseline,
            at: date, background: true, reloads: 0))
        let changed = cache(checked: now.addingTimeInterval(60), used: 43)
        XCTAssertFalse(WidgetReloadSchedule.needsReload(changed, since: baseline, at: changed.savedAt, background: true, reloads: 0))
        XCTAssertTrue(WidgetReloadSchedule.needsReload(changed, since: baseline, at: changed.savedAt, background: false, reloads: 40))
        var otherAccount = changed
        otherAccount.accountGeneration = "new-generation"
        XCTAssertTrue(WidgetReloadSchedule.needsReload(otherAccount, since: baseline, at: changed.savedAt, background: true, reloads: 0))
    }

    func testADayOfHeartbeatsAndTimelinesStaysWithinTheReloadAllowance() {
        var latest = cache(checked: now)
        var baseline = WidgetReloadSchedule.Baseline(cache: latest, at: now)
        var reloads = 1
        var nextTimeline = latest.nextReload(after: now, reloads: reloads)
        for minute in 1..<1440 {
            let date = now.addingTimeInterval(Double(minute) * 60)
            var requested = false
            if minute.isMultiple(of: 9) {
                latest = cache(checked: date)
                requested = WidgetReloadSchedule.needsReload(latest, since: baseline, at: date, background: true, reloads: reloads)
                if requested { baseline = .init(cache: latest, at: date) }
            }
            if requested || date >= nextTimeline {
                reloads += 1
                nextTimeline = latest.nextReload(after: date, reloads: reloads)
            }
        }
        XCTAssertLessThanOrEqual(reloads, 40)
        XCTAssertGreaterThanOrEqual(reloads, 24)
    }

    func testAFailedWidgetReadRetriesSoonWithoutExhaustingTheBudgetOrIgnoringServerWaits() {
        let old = cache(checked: now.addingTimeInterval(-2 * 3600))
        let failure = WidgetRefreshResult(cache: old, retryAt: now)
        XCTAssertEqual(failure.nextReload(after: now, reloads: 1), now.addingTimeInterval(300))
        XCTAssertEqual(failure.nextReload(after: now, reloads: 16), now.addingTimeInterval(3600))
        XCTAssertEqual(failure.nextReload(after: now, reloads: 32), now.addingTimeInterval(3600))
        let serverWait = now.addingTimeInterval(7200)
        XCTAssertEqual(WidgetRefreshResult(cache: old, retryAt: serverWait).nextReload(after: now, reloads: 1), serverWait)
        XCTAssertEqual(WidgetRefreshResult(cache: old).nextReload(after: now, reloads: 1), now.addingTimeInterval(3600))
    }

    func testAContinuouslyOfflineDayReservesRoomForHourlyRecovery() {
        var date = now
        var reloads = 1
        let end = now.addingTimeInterval(24 * 3600)
        while true {
            date = WidgetRefreshResult(cache: nil, retryAt: date).nextReload(after: date, reloads: reloads)
            if date >= end { break }
            reloads += 1
        }
        XCTAssertLessThanOrEqual(reloads, 40, "Five-minute retries cannot use the thirty-two half-hour allowance")
        XCTAssertGreaterThanOrEqual(reloads, 24, "Recovery continues after the short retry allowance")
    }

    func testOnlyTransientKeyFailuresRequestAShortWidgetRetry() {
        XCTAssertNil(WidgetRefreshResult.retryDate(cloudRetryAt: nil,
            keyFailures: [.expired("Key refused"), .notEntitled("Not on this plan"), .rateLimited(until: now.addingTimeInterval(3600))], now: now))
        XCTAssertEqual(WidgetRefreshResult.retryDate(cloudRetryAt: nil,
            keyFailures: [.expired("Key refused"), .unreachable], now: now), now)
        let serverWait = now.addingTimeInterval(3600)
        XCTAssertEqual(WidgetRefreshResult.retryDate(cloudRetryAt: serverWait,
            keyFailures: [.unreachable], now: now), serverWait, "A connection failure cannot shorten a server wait")
    }

    func testPresentationSavesCannotDelayAWidgetsOwnCloudRead() throws {
        var saved = cache(checked: now)
        saved.cloudReadAt = now.addingTimeInterval(-20 * 60)
        XCTAssertTrue(saved.needsWidgetRefresh(at: now, maxAge: 15 * 60))
        saved.cloudReadAt = now
        XCTAssertFalse(saved.needsWidgetRefresh(at: now, maxAge: 15 * 60))
        saved.items[0].provider.checkedAt = now.addingTimeInterval(-56 * 60)
        XCTAssertTrue(saved.needsWidgetRefresh(at: now, maxAge: 15 * 60))
        let legacy = cache(checked: now)
        let decoded = try RelayEnvelope.decoder.decode(ReadingCache.self, from: RelayEnvelope.encoder.encode(legacy))
        XCTAssertNil(decoded.cloudReadAt)
        XCTAssertTrue(decoded.needsWidgetRefresh(at: now, maxAge: 15 * 60))
    }

    func testChartWidgetRefreshesHistoryEvenAfterNonChartWidgetRefreshedWithoutHistory() throws {
        let start = now
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        let suite = "tokenroom.tests.widget-history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let legacyFixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/widget-cache-v1.json")
        let legacyDecoded = try RelayEnvelope.decoder.decode(ReadingCache.self, from: Data(contentsOf: legacyFixtureURL))
        XCTAssertNil(legacyDecoded.historyReadAt)
        XCTAssertTrue(legacyDecoded.needsWidgetRefresh(at: start, maxAge: 15 * 60, includeHistory: true))

        var macHistory = UsageHistory(endingAt: start)
        macHistory.record(10, at: start)

        func makeSource(used: Double, at date: Date) -> RelayMerge.Source {
            let provider = RelayProvider(
                id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757",
                state: "live", checkedAt: date, fetchedAt: date, primaryWindowID: "weekly",
                windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: start.addingTimeInterval(7 * 86_400))]
            )
            return RelayMerge.Source(
                id: "src-mac",
                label: "Mac",
                envelope: RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: date, providers: [provider]),
                kind: .mac
            )
        }

        func refresh(used: Double, at date: Date, includeHistory: Bool) throws {
            let previous = PhoneCacheAccess.load(at: url, defaults: defaults)
            let source = makeSource(used: used, at: date)
            let fetched: [String: RelayHistory] = includeHistory
                ? ["src-mac": RelayHistory(series: [RelayHistory.key(provider: "claude", window: "weekly"): macHistory])]
                : [:]
            var histories = fetched
            if !includeHistory, let saved = previous?.historiesBySource["src-mac"] {
                histories["src-mac"] = saved
            }
            let output = ReadingAssembler.assemble(sources: [source], histories: histories, now: date)
            var next = ReadingCache(savedAt: date, isSample: false, items: output.connected)
            next.cloudReadAt = date
            next.historyReadAt = includeHistory ? date : previous?.historyReadAt
            next.relaySnapshot = .init(checkedAt: date, sources: [.init(source)])
            _ = try PhoneCacheAccess.commit(next, at: url, defaults: defaults, generation: PhoneCacheAccess.generation(in: defaults), now: date)
        }

        try refresh(used: 10, at: start, includeHistory: true)
        var nonChartReads = 0
        var chartReads = 0
        for cycle in 1...20 {
            let date = start.addingTimeInterval(Double(cycle) * 16 * 60)
            let used = 10 + Double(cycle) * 4
            macHistory.record(used, at: date)
            if try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults)).needsWidgetRefresh(at: date, maxAge: 15 * 60, includeHistory: false) {
                nonChartReads += 1
                try refresh(used: used, at: date, includeHistory: false)
            }
            let afterSmall = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
            XCTAssertFalse(afterSmall.needsWidgetRefresh(at: date.addingTimeInterval(1), maxAge: 15 * 60, includeHistory: false))
            if afterSmall.needsWidgetRefresh(at: date.addingTimeInterval(1), maxAge: 15 * 60, includeHistory: true) {
                chartReads += 1
                try refresh(used: used, at: date.addingTimeInterval(1), includeHistory: true)
            }
            let afterLarge = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
            XCTAssertFalse(afterLarge.needsWidgetRefresh(at: date.addingTimeInterval(2), maxAge: 15 * 60, includeHistory: true))
        }
        let shown = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults)?.items.first)
        XCTAssertEqual(nonChartReads, 20)
        XCTAssertEqual(chartReads, 20)
        XCTAssertEqual(shown.history["weekly"]?.points.last?.used, 90)

        let t0 = start
        let t1 = start.addingTimeInterval(20 * 60)
        let t2 = t1.addingTimeInterval(5)
        var oldHist = UsageHistory(endingAt: t0)
        oldHist.record(10, at: t0)
        var freshHist = UsageHistory(endingAt: t1)
        freshHist.record(10, at: t0)
        freshHist.record(75, at: t1)
        let src1 = makeSource(used: 75, at: t1)
        let src2 = makeSource(used: 78, at: t2)
        let largeOutput = ReadingAssembler.assemble(sources: [src1], histories: ["src-mac": RelayHistory(series: [RelayHistory.key(provider: "claude", window: "weekly"): freshHist])], now: t1)
        var largeCache = ReadingCache(savedAt: t1, isSample: false, items: largeOutput.connected)
        largeCache.cloudReadAt = t1
        largeCache.historyReadAt = t1
        largeCache.relaySnapshot = .init(checkedAt: t1, sources: [.init(src1)])

        let smallOutput = ReadingAssembler.assemble(sources: [src2], histories: ["src-mac": RelayHistory(series: [RelayHistory.key(provider: "claude", window: "weekly"): oldHist])], now: t2)
        var smallCache = ReadingCache(savedAt: t2, isSample: false, items: smallOutput.connected)
        smallCache.cloudReadAt = t2
        smallCache.historyReadAt = t0
        smallCache.relaySnapshot = .init(checkedAt: t2, sources: [.init(src2)])

        let mergedSmallAfterLarge = largeCache.mergingUpdate(smallCache, now: t2)
        XCTAssertEqual(mergedSmallAfterLarge.cloudReadAt, t2)
        XCTAssertEqual(mergedSmallAfterLarge.historyReadAt, t1)
        XCTAssertEqual(mergedSmallAfterLarge.items.first?.provider.windows.first?.used, 78)
        XCTAssertEqual(mergedSmallAfterLarge.items.first?.history["weekly"]?.points.last?.used, 75)

        let mergedLargeAfterSmall = smallCache.mergingUpdate(largeCache, now: t2)
        XCTAssertEqual(mergedLargeAfterSmall.cloudReadAt, t2)
        XCTAssertEqual(mergedLargeAfterSmall.historyReadAt, t1)
        XCTAssertEqual(mergedLargeAfterSmall.items.first?.provider.windows.first?.used, 78)
        XCTAssertEqual(mergedLargeAfterSmall.items.first?.history["weekly"]?.points.last?.used, 75)
    }

    func testPhoneConnectionFailuresHaveAShortRetryAndServerWaitsStillWin() {
        for code in [CKError.Code.networkUnavailable, .networkFailure] {
            let error = CKError(code)
            guard case .retry(let delay, _) = RelayErrorPolicy.outcome(for: error, defaultRetry: 300, networkRetry: 15) else {
                return XCTFail("A connection failure retries")
            }
            XCTAssertEqual(delay, 15)
            XCTAssertTrue(RelayErrorPolicy.isConnectionFailure(error))
            let server = CKError(code, userInfo: [CKErrorRetryAfterKey: 90.0])
            XCTAssertFalse(RelayErrorPolicy.isConnectionFailure(server))
            guard case .retry(let asked, _) = RelayErrorPolicy.outcome(for: server, defaultRetry: 300, networkRetry: 15) else {
                return XCTFail("The server's explicit wait remains")
            }
            XCTAssertEqual(asked, 90)
        }
        guard case .retry(let delay, _) = RelayErrorPolicy.outcome(for: CKError(.requestRateLimited), defaultRetry: 300, networkRetry: 15) else {
            return XCTFail("Rate limits retain their wait")
        }
        XCTAssertEqual(delay, 300)
    }
}
