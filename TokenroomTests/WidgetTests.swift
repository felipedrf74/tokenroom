import XCTest
@testable import Tokenroom

final class WidgetTests: XCTestCase {
    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach(TestDefaults.remove)
        suites = []
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let suite = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(suite.name)
        return suite.defaults
    }

    private func makeCacheURL() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        folders.append(folder)
        return folder.appendingPathComponent(ReadingCache.fileName)
    }

    private func window(_ id: String, kind: String = "weekly", used: Double, resetsIn: TimeInterval, from start: Date? = nil) -> RelayWindow {
        RelayWindow(id: id, kind: kind, title: id.capitalized, used: used, resetsAt: (start ?? now).addingTimeInterval(resetsIn))
    }

    private func reading(_ windows: [RelayWindow], state: String = "live") -> RelayProvider {
        RelayProvider(
            id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: state,
            checkedAt: now, fetchedAt: now, primaryWindowID: windows.first?.id, windows: windows
        )
    }

    func testAResetWorkedOutFromTheClockIsTheSameReset() {
        let onTheHour = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 17))!
        func cache(resetsAt reset: Date) -> ReadingCache {
            let provider = reading([RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 40, resetsAt: reset)])
            return ReadingCache(savedAt: now, isSample: false, items: [ReadingCache.Item(provider: provider, source: "Mac")])
        }
        let early = cache(resetsAt: onTheHour.addingTimeInterval(-1))
        let late = cache(resetsAt: onTheHour.addingTimeInterval(1))
        XCTAssertEqual(early.reloadSignature, late.reloadSignature, "No widget reload for it")
        XCTAssertEqual(early.materialHash, late.materialHash, "Nor a send")
    }

    func testAReadingLiveAgainWithTheSameNumbersIsAChangeForWidgetsAndTheWatch() {
        func given(at date: Date) -> ReadingCache {
            var provider = reading([window("weekly", used: 40, resetsIn: 3 * 86_400)])
            provider.checkedAt = date
            provider.fetchedAt = date
            return ReadingCache(savedAt: date, isSample: false, items: [ReadingCache.Item(provider: provider, source: "Mac")])
        }
        let earlier = given(at: now)
        let woke = now.addingTimeInterval(3 * 3600)
        let again = given(at: woke)
        XCTAssertEqual(again.materialHash, earlier.materialHash, "Check times alone don't count")
        XCTAssertNotEqual(again.materialHash(at: woke), earlier.materialHash(at: woke), "Widgets show the earlier one stale by now")
        XCTAssertNotEqual(again.reloadSignature(at: woke), earlier.reloadSignature(at: woke), "Worth a reload from the background too")

        let soon = now.addingTimeInterval(10 * 60)
        XCTAssertEqual(given(at: soon).materialHash(at: soon), earlier.materialHash(at: soon), "Within the hour, nothing to reload for")
        XCTAssertEqual(given(at: soon).reloadSignature(at: soon), earlier.reloadSignature(at: soon))
    }

    func testTheWatchReloadsComplicationsForAReadingLiveAgain() {
        func handover(at date: Date) -> ReadingCache {
            var provider = reading([window("weekly", used: 40, resetsIn: 3 * 86_400)])
            provider.checkedAt = date
            provider.fetchedAt = date
            return ReadingCache(savedAt: date, isSample: false, items: [ReadingCache.Item(provider: provider, source: "Mac")])
        }
        let drawn = handover(at: now)
        let woke = now.addingTimeInterval(3 * 3600)
        let merged = drawn.mergingUpdate(handover(at: woke), now: woke)
        XCTAssertEqual(merged.materialHash, drawn.materialHash, "As saved, nothing but check times moved")
        let change = merged.changes(since: drawn, at: woke)
        XCTAssertTrue(change.shown)
        XCTAssertTrue(change.worthReload)

        let soon = now.addingTimeInterval(10 * 60)
        let unchanged = drawn.mergingUpdate(handover(at: soon), now: soon).changes(since: drawn, at: soon)
        XCTAssertFalse(unchanged.shown, "Within the hour, nothing to reload for")
        XCTAssertFalse(unchanged.worthReload)
        XCTAssertTrue(drawn.changes(since: nil, at: now).shown, "A first cache is always shown")

        var saved = drawn
        for beat in 1...8 {
            let date = now.addingTimeInterval(Double(beat) * 30 * 60)
            let next = saved.mergingUpdate(handover(at: date.addingTimeInterval(-60)), now: date)
            let beatChange = next.changes(since: saved, at: date)
            XCTAssertFalse(beatChange.shown, "Heartbeat \(beat)")
            XCTAssertFalse(beatChange.worthReload, "Heartbeat \(beat)")
            saved = next
        }

        saved = handover(at: now.addingTimeInterval(6 * 60))
        for beat in 1...8 {
            let date = now.addingTimeInterval(Double(beat) * 30 * 60)
            let next = saved.mergingUpdate(handover(at: date.addingTimeInterval(6 * 60)), now: date)
            XCTAssertEqual(next.items.first?.provider.checkedAt, date.addingTimeInterval(6 * 60), "Each heartbeat is taken: \(beat)")
            let beatChange = next.changes(since: saved, at: date)
            XCTAssertFalse(beatChange.shown, "Fast heartbeat \(beat)")
            XCTAssertFalse(beatChange.worthReload, "Fast heartbeat \(beat)")
            saved = next
        }
    }

    private func cache(savedAt: Date, used: Double, isSample: Bool = false) -> ReadingCache {
        let provider = reading([window("weekly", used: used, resetsIn: 3 * 86_400)])
        return ReadingCache(savedAt: savedAt, isSample: isSample, items: [ReadingCache.Item(provider: provider, source: "Mac")])
    }

    func testACheckThatCarriesOnWhenCancelledIsGivenUpOnAtItsBudget() async {
        let started = Date()
        let result = await StubbornClient(delay: 3).fetchWithinBudget(0.1)
        XCTAssertEqual(result, .failure(.unreachable))
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "A hard limit: the check isn't waited for, like iCloud's account status")
    }

    func testTheCheckLeftBehindIsCancelled() async {
        let cancelled = expectation(description: "The check that ran out of time is cancelled")
        let result = await SleepingClient { cancelled.fulfill() }.fetchWithinBudget(0.1)
        XCTAssertEqual(result, .failure(.unreachable))
        await fulfillment(of: [cancelled], timeout: 1)
    }

    func testCancellingTheCallerCancelsTheCheckAndReturnsAtOnce() async {
        let cancelled = expectation(description: "The check sees the caller's cancellation")
        let started = Date()
        let caller = Task {
            let result = await SleepingClient { cancelled.fulfill() }.fetchWithinBudget(10)
            return (result, Task.isCancelled)
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        caller.cancel()
        let (result, isCancelled) = await caller.value
        XCTAssertEqual(result, .failure(.unreachable))
        XCTAssertTrue(isCancelled, "The Mac can still tell a cancelled pass's checks aren't attempts")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        await fulfillment(of: [cancelled], timeout: 1)
    }

    func testACallerCancelledOnArrivalGetsTheFallbackAtOnce() async {
        let caller = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            return await TimeLimit.run(10, otherwise: -1) {
                await stubbornWait(3)
                return 1
            }
        }
        caller.cancel()
        let started = Date()
        let answer = await caller.value
        XCTAssertEqual(answer, -1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testAnAnswerInTimeIsKept() async throws {
        let window = QuotaWindow(id: "key-limit", kind: .monthly, title: "This month", usedPercent: 40, resetsAt: now.addingTimeInterval(86_400))
        let snapshot = try QuotaSnapshot.headlined(by: [window], provider: .openrouter, fetchedAt: now)
        let result = await QuickClient(result: .success(snapshot)).fetchWithinBudget(1)
        XCTAssertEqual(result, .success(snapshot))
        let nothing: Int? = await TimeLimit.run(1, otherwise: 5) { nil }
        XCTAssertNil(nothing, "Nil is an answer too, not a timeout")
    }

    func testComplicationLoadsARecentWatchCacheOnce() async throws {
        let url = makeCacheURL()
        let saved = cache(savedAt: now.addingTimeInterval(-60), used: 40)
        try saved.save(to: url)
        var loads = 0
        let shown = await RelayReadings.cache(
            at: url, maxAge: 15 * 60, budget: 6, now: now, defaults: makeDefaults(),
            load: { url, defaults in
                loads += 1
                return RelayReadings.cached(at: url, defaults: defaults)
            },
            readOutcome: {
                XCTFail("A recent cache should skip iCloud")
                return .failed
            }
        )
        XCTAssertEqual(shown, saved)
        XCTAssertEqual(loads, 1)
    }

    func testComplicationRereadsPhoneHandoffAfterICloudFailure() async throws {
        let url = makeCacheURL()
        try cache(savedAt: now.addingTimeInterval(-3600), used: 40).save(to: url)
        let handoff = cache(savedAt: now, used: 70)
        let shown = await RelayReadings.cache(
            at: url, maxAge: 15 * 60, budget: 6, now: now, defaults: makeDefaults(),
            readOutcome: {
                do { try handoff.save(to: url) } catch { XCTFail("Could not save handoff") }
                return .failed
            }
        )
        XCTAssertEqual(shown, handoff)
    }

    func testComplicationsShowTheirCacheWhenICloudIsSlow() async throws {
        let url = makeCacheURL()
        let saved = cache(savedAt: now.addingTimeInterval(-3600), used: 40)
        try saved.save(to: url)
        let fresh = cache(savedAt: now, used: 70)
        let started = Date()
        let shown = await RelayReadings.cache(at: url, maxAge: 15 * 60, budget: 0.1, now: now) {
            await stubbornWait(3)
            return fresh
        }
        XCTAssertEqual(shown, saved)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "The complication's seconds are a hard limit")
        XCTAssertEqual(ReadingCache.load(from: url), saved)
    }

    func testComplicationsSaveWhatICloudSends() async throws {
        let url = makeCacheURL()
        try cache(savedAt: now.addingTimeInterval(-3600), used: 40).save(to: url)
        let fresh = cache(savedAt: now, used: 70)
        let shown = await RelayReadings.cache(at: url, maxAge: 15 * 60, budget: 1, now: now) { fresh }
        XCTAssertEqual(shown, fresh)
        XCTAssertEqual(ReadingCache.load(from: url), fresh, "Saved for the next timeline")
    }

    func testARecentCacheIsShownWithoutReadingICloud() async throws {
        let url = makeCacheURL()
        let saved = cache(savedAt: now.addingTimeInterval(-60), used: 40)
        try saved.save(to: url)
        let read = expectation(description: "iCloud read")
        read.isInverted = true
        let shown = await RelayReadings.cache(at: url, maxAge: 15 * 60, budget: 1, now: now) {
            read.fulfill()
            return nil
        }
        XCTAssertEqual(shown, saved)
        await fulfillment(of: [read], timeout: 0.1)
    }

    func testAnOldSampleCacheAgesLikeAnyOther() {
        let maxAge: TimeInterval = 15 * 60
        let sample = SampleData.cache(now: now.addingTimeInterval(-3600))
        XCTAssertFalse(RelayReadings.isRecent(sample, maxAge: maxAge, now: now, keepsSamples: false), "Samples the iPhone once sent don't outlive sample mode")
        XCTAssertTrue(RelayReadings.isRecent(sample, maxAge: maxAge, now: now, keepsSamples: true), "Debug builds keep them, for screenshots")
        XCTAssertTrue(RelayReadings.isRecent(SampleData.cache(now: now), maxAge: maxAge, now: now.addingTimeInterval(60), keepsSamples: false))
        XCTAssertFalse(RelayReadings.isRecent(cache(savedAt: now.addingTimeInterval(-3600), used: 40), maxAge: maxAge, now: now, keepsSamples: true))
    }

    func testTheReloadLogCountsEachWidgetOnItsOwn() {
        let defaults = makeDefaults()
        for minute in 0..<20 {
            WidgetReloadLog.record("usage-systemSmall-claude", at: now.addingTimeInterval(Double(minute - 60) * 60), defaults: defaults)
        }
        var reloads = 0
        for minute in 0..<25 {
            reloads = WidgetReloadLog.record("usage-systemMedium-automatic", at: now.addingTimeInterval(Double(minute - 60) * 60), defaults: defaults)
        }
        XCTAssertEqual(reloads, 25, "That widget's own count, this build included")
        XCTAssertEqual(WidgetReloadLog.count(lastDayBefore: now, defaults: defaults), 25, "The busiest widget, not all of them added up")
    }

    func testTheReloadLogForgetsAfterTwoDays() {
        let defaults = makeDefaults()
        defaults.set([now.timeIntervalSince1970], forKey: WidgetReloadLog.defaultsKey)
        XCTAssertEqual(WidgetReloadLog.count(lastDayBefore: now, defaults: defaults), 0, "An earlier build's single list doesn't say which widget reloaded")
        WidgetReloadLog.record("small", at: now.addingTimeInterval(-50 * 3600), defaults: defaults)
        WidgetReloadLog.record("medium", at: now.addingTimeInterval(-30 * 3600), defaults: defaults)
        XCTAssertEqual(WidgetReloadLog.record("small", at: now, defaults: defaults), 1)
        let kept = defaults.dictionary(forKey: WidgetReloadLog.defaultsKey) as? [String: [Double]]
        XCTAssertEqual(kept?["small"]?.count, 1, "Older than two days is dropped")
        XCTAssertEqual(kept?["medium"]?.count, 1)
        XCTAssertEqual(WidgetReloadLog.count(lastDayBefore: now, defaults: defaults), 1, "Kept for two days, counted for one")
    }

    func testAWidgetWaitsTheHourOnceItHasReloaded32TimesInADay() {
        let busy = [ReadingCache.Item(provider: reading([window("session", kind: "session", used: 90, resetsIn: 3 * 3600)]), source: "Mac")]
        XCTAssertEqual(WidgetSchedule.nextReload(after: now, items: busy, reloads: 31), now.addingTimeInterval(30 * 60))
        XCTAssertEqual(WidgetSchedule.nextReload(after: now, items: busy, reloads: 32), now.addingTimeInterval(3600))
        XCTAssertEqual(WidgetSchedule.nextReload(after: now, items: [], reloads: 1), now.addingTimeInterval(3600))
    }

    func testADayBusyThroughoutStaysWithinFortyReloadsAWidget() {
        let defaults = makeDefaults()
        var builds: [Date] = []
        var time = now
        while time < now.addingTimeInterval(3 * 86_400) {
            builds.append(time)
            let reloads = WidgetReloadLog.record("usage-systemSmall-automatic", at: time, defaults: defaults)
            let session = window("session", kind: "session", used: 90, resetsIn: 3 * 3600, from: time)
            time = WidgetSchedule.nextReload(after: time, items: [ReadingCache.Item(provider: reading([session]), source: "Mac")], reloads: reloads)
        }
        let busiestDay = builds.map { start in builds.filter { $0 >= start && $0 < start.addingTimeInterval(86_400) }.count }.max() ?? 0
        XCTAssertLessThanOrEqual(busiestDay, 40, "WidgetKit's budget is about 40 a widget")
        XCTAssertGreaterThan(busiestDay, 24, "Still more often than hourly while busy")
    }

    func testTheSmartStackOffersABusyWeekBesideASessionResettingSoon() throws {
        let provider = reading([
            window("weekly", used: 92, resetsIn: 3 * 86_400),
            window("session", kind: "session", used: 10, resetsIn: 3 * 3600),
        ])
        let spans = WidgetSchedule.relevance(of: provider, now: now)
        XCTAssertEqual(spans.map(\.window.id), ["session", "weekly"])
        let session = try XCTUnwrap(spans.first)
        XCTAssertEqual(session.span, now...now.addingTimeInterval(3 * 3600), "The session until its reset")
        let weekly = try XCTUnwrap(spans.last)
        XCTAssertEqual(weekly.span, now...now.addingTimeInterval(12 * 3600), "The week at 92% for the next half day")
    }

    func testTheSmartStackOffersEachWindowOnceAndOnlyLiveOnes() {
        let busySession = reading([window("session", kind: "session", used: 85, resetsIn: 2 * 3600)])
        XCTAssertEqual(WidgetSchedule.relevance(of: busySession, now: now).map(\.window.id), ["session"], "A session at 85% is offered once")

        let nearlySpent = reading([window("weekly", used: 91, resetsIn: 5 * 3600)])
        let spans = WidgetSchedule.relevance(of: nearlySpent, now: now)
        XCTAssertEqual(spans.map(\.window.id), ["weekly"])
        XCTAssertEqual(spans.first?.span, now...now.addingTimeInterval(5 * 3600), "Until the reset, not past it")

        XCTAssertTrue(WidgetSchedule.relevance(of: reading([window("weekly", used: 40, resetsIn: 3 * 86_400)]), now: now).isEmpty, "Nothing near a limit or a reset")
        XCTAssertTrue(WidgetSchedule.relevance(of: reading([window("weekly", used: 95, resetsIn: -60)]), now: now).isEmpty, "Nor a window that has already reset")
        XCTAssertTrue(WidgetSchedule.relevance(of: reading([window("weekly", used: 92, resetsIn: 3600)], state: "stale"), now: now).isEmpty, "Nor a reading that isn't live")
    }

    func testSmartStackDoesNotTreatIndividuallyStaleWindowAsLive() {
        var oldLimit = window("limit-opus", used: 92, resetsIn: 2 * 86_400)
        oldLimit.observedAt = now.addingTimeInterval(-2 * 3600)
        var freshSession = window("session", kind: "session", used: 15, resetsIn: 3 * 3600)
        freshSession.observedAt = now
        let provider = reading([freshSession, oldLimit])
        XCTAssertEqual(WidgetSchedule.relevance(of: provider, now: now).map(\.window.id), ["session"])

        let staleState = WatchResetSoonState(provider: provider, window: oldLimit, date: now)
        XCTAssertTrue(staleState.isStale)
        XCTAssertFalse(staleState.isLive)
        XCTAssertFalse(staleState.isAwaiting)
        XCTAssertEqual(staleState.staleCheckedAt, oldLimit.observedAt)
        XCTAssertTrue(staleState.staleFooter(now: now, timeZone: TimeZone(identifier: "UTC")!).hasPrefix("As of "))

        let liveState = WatchResetSoonState(provider: provider, window: freshSession, date: now)
        XCTAssertFalse(liveState.isStale)
        XCTAssertTrue(liveState.isLive)

        var futureLimit = window("limit-sonnet", used: 95, resetsIn: 2 * 86_400)
        futureLimit.observedAt = now.addingTimeInterval(2 * 3600)
        let futureState = WatchResetSoonState(provider: reading([futureLimit]), window: futureLimit, date: now)
        XCTAssertTrue(futureState.isStale)
        XCTAssertFalse(futureState.isLive)
        XCTAssertNil(futureState.staleCheckedAt)
        XCTAssertEqual(futureState.staleFooter(now: now), "Stale")
    }

    func testWatchComplicationTimelineEvaluatesEachDateOnce() {
        let providers: [(String, Double, TimeInterval, TimeInterval)] = [
            ("claude", 88, 1200, -1200),
            ("openai", 76, 2400, -1500),
            ("cursor", 68, 3600, -1800),
            ("grok", 60, 4800, -2100),
            ("copilot", 52, 6000, -2400),
            ("gemini", 44, 7200, -2700),
            ("openrouter", 36, 8400, -3000),
            ("antigravity", 28, 9600, -3300),
            ("windsurf", 22, 10_800, -600),
            ("kiro", 18, 12_000, -900),
            ("zed", 15, 13_200, -300),
            ("amp", 12, 14_400, -450),
        ]
        let items: [ReadingCache.Item] = providers.enumerated().map { index, spec in
            let checked = now.addingTimeInterval(spec.3)
            let windows = [
                window("session", kind: "session", used: spec.1, resetsIn: spec.2),
                window("weekly", kind: "weekly", used: max(5, spec.1 - 10), resetsIn: spec.2 + 5400 + Double(index) * 300),
            ]
            var provider = reading(windows)
            provider.id = spec.0
            provider.name = spec.0.capitalized
            provider.checkedAt = checked
            provider.fetchedAt = checked
            return ReadingCache.Item(provider: provider, source: "Mac")
        }
        let cache = ReadingCache(savedAt: now, isSample: false, items: items)
        let horizon = now.addingTimeInterval(8 * 3600)

        var unmemoizedCalls = 0
        func unmemoizedPresent(_ date: Date) -> ReadingCache {
            unmemoizedCalls += 1
            return cache.presented(at: date)
        }
        let oldBoundaries = cache.boundaryEntries(after: now, until: horizon) { date in
            Set(unmemoizedPresent(date).items.prefix(3).map(\.id))
        }
        let oldDates = [now] + oldBoundaries
        let oldEntries = oldDates.map { ($0, unmemoizedPresent($0).items) }
        let oldNextReload = WidgetSchedule.nextReload(after: now, items: unmemoizedPresent(now).items, reloads: 5)

        var memoizedCalls = 0
        let presentations = cache.timelinePresentations(after: now, until: horizon, drawnCount: 3) { source, date in
            memoizedCalls += 1
            return source.presented(at: date)
        }
        let newNextReload = WidgetSchedule.nextReload(after: now, items: presentations.first?.cache.items ?? [], reloads: 5)

        XCTAssertEqual(presentations.map(\.date), oldDates)
        XCTAssertEqual(presentations.map(\.cache.items), oldEntries.map(\.1))
        XCTAssertEqual(newNextReload, oldNextReload)
        XCTAssertEqual(memoizedCalls, oldDates.count)
        XCTAssertEqual(oldDates.count, 32)
        XCTAssertEqual(unmemoizedCalls, 55)
        XCTAssertLessThan(memoizedCalls, unmemoizedCalls)
    }
}

private func stubbornWait(_ seconds: TimeInterval) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            continuation.resume()
        }
    }
}

private struct StubbornClient: ProviderClient {
    var delay: TimeInterval
    var provider: Provider { .openrouter }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        await stubbornWait(delay)
        return .failure(.parse)
    }
}

private struct SleepingClient: ProviderClient {
    var onCancel: @Sendable () -> Void
    var provider: Provider { .openrouter }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        do {
            try await Task.sleep(nanoseconds: 10_000_000_000)
        } catch {
            onCancel()
        }
        return .failure(.parse)
    }
}

private struct QuickClient: ProviderClient {
    var result: Result<QuotaSnapshot, ProviderError>
    var provider: Provider { .openrouter }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        result
    }
}
