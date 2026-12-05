import SwiftUI
import XCTest
@testable import Tokenroom

final class UsageFreshnessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        suites = []
        folders = []
        super.tearDown()
    }

    private func provider(_ id: String, checked: Date, used: Double = 40, resetsAt: Date? = nil) -> RelayProvider {
        let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used,
                                 resetsAt: resetsAt ?? now.addingTimeInterval(3 * 86_400), periodSec: 7 * 86_400)
        return RelayProvider(id: id, name: id, shortName: id, monogram: "X", tint: "#000000", state: "live",
                             checkedAt: checked, primaryWindowID: window.id, windows: [window])
    }

    private func item(_ id: String, checked: Date, used: Double = 40, resetsAt: Date? = nil) -> ReadingCache.Item {
        .init(provider: provider(id, checked: checked, used: used, resetsAt: resetsAt), source: "Mac")
    }

    private func storage() throws -> (defaults: UserDefaults, url: URL) {
        let suite = "tokenroom.tests.usage-freshness.\(UUID().uuidString)"
        suites.append(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return (defaults, folder.appendingPathComponent(ReadingCache.fileName))
    }

    func testNoReadingIsShownAsCurrentPastItsLimitAtAnyAge() {
        var generator = DeterministicTestRNG(seed: 0x544F_4B45_4E01)
        for id in Provider.allCases.map(\.rawValue) {
            let ages: [TimeInterval] = [-600, 0, ReadingFreshness.agingFloor - 1, ReadingFreshness.agingFloor,
                                        ReadingFreshness.staleAfter, ReadingFreshness.staleAfter + 1,
                                        ReadingFreshness.expiresAfter, ReadingFreshness.expiresAfter + 1]
                + (0..<400).map { _ in TimeInterval(Int.random(in: -600...(9 * 86_400), using: &generator)) }
            for age in ages {
                let raw = provider(id, checked: now.addingTimeInterval(-age))
                guard let shown = ReadingFreshness.present(raw, fallback: now, now: now) else {
                    XCTAssertGreaterThan(age, ReadingFreshness.expiresAfter, "\(id) at \(age)s left out though not expired")
                    continue
                }
                let tier = ReadingFreshness.tier(shown, now: now)
                if age > ReadingFreshness.staleAfter {
                    XCTAssertEqual(tier, .stale, "\(id) \(age)s old must be stale")
                    XCTAssertFalse(shown.isLive, "\(id) \(age)s old must not count as live for alerts")
                    XCTAssertTrue(shown.message?.contains("ago") == true, "\(id) \(age)s old must carry its age")
                } else if age >= ReadingFreshness.agingAfter(raw) {
                    XCTAssertEqual(tier, .aging, "\(id) \(age)s old must say it is aging")
                } else {
                    XCTAssertEqual(tier, .fresh, "\(id) \(age)s old is current")
                }
            }
        }
    }

    func testAgingStartsLaterForProvidersCheckedLessOften() {
        let anthropic = provider(Provider.anthropicOrg.rawValue, checked: now)
        XCTAssertEqual(ReadingFreshness.agingAfter(anthropic), max(ReadingFreshness.agingFloor, 2 * Provider.anthropicOrg.minimumInterval))
        XCTAssertEqual(ReadingFreshness.agingAfter(provider(Provider.claude.rawValue, checked: now)), ReadingFreshness.agingFloor)
        XCTAssertLessThanOrEqual(ReadingFreshness.agingAfter(anthropic), ReadingFreshness.staleAfter)
    }

    func testPresentationScheduleRedrawsAtEveryBoundaryBeforeTheNextMinute() {
        var generator = DeterministicTestRNG(seed: 0x544F_4B45_4E02)
        for _ in 0..<50 {
            let items = (0..<4).map { index in
                item("p\(index)", checked: now.addingTimeInterval(-TimeInterval(Int.random(in: 0...7200, using: &generator))),
                     resetsAt: now.addingTimeInterval(TimeInterval(Int.random(in: 1...7200, using: &generator))))
            }
            let cache = ReadingCache(savedAt: now, isSample: false, items: items)
            let schedule = PresentationSchedule(boundaries: cache.presentationBoundaries)
            let horizon = now.addingTimeInterval(3 * 3600)
            var entries: [Date] = []
            let iterator = schedule.entries(from: now, mode: .normal)
            while let date = iterator.next(), date <= horizon { entries.append(date) }
            XCTAssertEqual(entries, entries.sorted(), "Entries only move forward")
            XCTAssertEqual(Set(entries).count, entries.count, "No entry twice")
            for boundary in cache.presentationBoundaries where boundary > now && boundary <= horizon {
                XCTAssertTrue(entries.contains(boundary), "A boundary at \(boundary.timeIntervalSince(now))s is drawn when it happens")
            }
            for (first, second) in zip(entries, entries.dropFirst()) {
                XCTAssertLessThanOrEqual(second.timeIntervalSince(first), 60.000_1, "Never more than a minute between redraws")
                let tiers = { (date: Date) in
                    Dictionary(uniqueKeysWithValues: cache.presented(at: date).items.map { ($0.id, ReadingFreshness.tier($0.provider, now: date)) })
                }
                let resets = { (date: Date) in cache.items.map { $0.provider.windows.map { $0.isAwaitingReading(at: date) } } }
                guard second.timeIntervalSince(first) > 2 * ReadingFreshness.boundaryStep else { continue }
                let probe = first.addingTimeInterval(ReadingFreshness.boundaryStep + (second.timeIntervalSince(first) - ReadingFreshness.boundaryStep) / 2)
                XCTAssertEqual(tiers(first.addingTimeInterval(ReadingFreshness.boundaryStep)), tiers(probe), "What a tile says between two redraws is what it said at the first")
                XCTAssertEqual(resets(first), resets(probe), "A reset between two redraws would be drawn late")
            }
        }
    }

    func testWidgetTimelineKeepsTheDrawnProvidersBoundariesBeforeOthers() {
        let drawn = item("drawn", checked: now.addingTimeInterval(-3000), resetsAt: now.addingTimeInterval(7 * 3600))
        var items: [ReadingCache.Item] = [drawn]
        for index in 0..<40 {
            let offset = TimeInterval(index)
            let checked: Date = now.addingTimeInterval(offset * 30 - 3600)
            let resetsAt: Date = now.addingTimeInterval(offset * 60 + 300)
            items.append(item("other\(index)", checked: checked, resetsAt: resetsAt))
        }
        let cache = ReadingCache(savedAt: now, isSample: false, items: items)
        let horizon = now.addingTimeInterval(8 * 3600)
        let staleAt = now.addingTimeInterval(601)
        let resetAt = now.addingTimeInterval(7 * 3600)
        XCTAssertFalse(Array(cache.presentationDates(after: now, until: horizon).prefix(31)).contains(resetAt),
                       "The old cap cut the drawn provider's reset")
        let kept = cache.boundaryEntries(after: now, until: horizon) { _ in ["drawn"] }
        XCTAssertTrue(kept.contains(staleAt), "The drawn reading goes stale on screen")
        XCTAssertTrue(kept.contains(resetAt), "The drawn reading's reset is kept")
        XCTAssertLessThanOrEqual(kept.count, 31)
        XCTAssertEqual(kept, kept.sorted())
    }

    func testOlderWriterFinishingLastCannotRollTheCacheBack() throws {
        let storage = try storage()
        let generation = UUID().uuidString
        storage.defaults.set(generation, forKey: PhoneCacheAccess.generationKey)
        let started = now
        let widget = ReadingCache(savedAt: started, isSample: false, items: [item("claude", checked: now.addingTimeInterval(-600), used: 42)])
        let app = ReadingCache(savedAt: started.addingTimeInterval(5), isSample: false, items: [item("claude", checked: now, used: 84)])
        let first = try XCTUnwrap(PhoneCacheAccess.commit(app, at: storage.url, defaults: storage.defaults, generation: generation, now: now))
        XCTAssertEqual(first.items.first?.provider.primaryWindow?.used, 84)
        let late = try XCTUnwrap(PhoneCacheAccess.commit(widget, at: storage.url, defaults: storage.defaults, generation: generation, now: now))
        XCTAssertEqual(late.items.first?.provider.primaryWindow?.used, 84, "The late writer gets back what was committed")
        XCTAssertEqual(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults)?.items.first?.provider.primaryWindow?.used, 84,
                       "Disk keeps the newer reading")
    }

    private func snapshot(_ id: String, checked: Date, used: Double) -> ReadingCache.SourceSnapshot {
        var reading = provider("claude", checked: checked, used: used)
        reading.fetchedAt = checked
        return .init(.init(id: id, label: "Mac", envelope: .init(producer: "mac", appVersion: "1", checkedAt: checked, providers: [reading]), kind: .mac))
    }

    private func local(_ id: String, envelopeAt: Date, checked: Date, used: Double) -> ReadingCache.SourceSnapshot {
        var reading = provider("openrouter", checked: checked, used: used)
        reading.fetchedAt = checked
        return .init(.init(id: id, label: "This iPhone", envelope: .init(producer: "iphone", appVersion: "1", checkedAt: envelopeAt, providers: [reading]), kind: .thisPhone))
    }

    func testALateWidgetCannotBringBackACollectorTheAppSawRemoved() throws {
        let storage = try storage()
        let generation = UUID().uuidString
        storage.defaults.set(generation, forKey: PhoneCacheAccess.generationKey)
        let widgetStart = now
        var widget = ReadingCache(savedAt: widgetStart, isSample: false, items: [])
        widget.relaySnapshot = .init(checkedAt: widgetStart, sources: [snapshot("mac", checked: widgetStart, used: 40)])
        var app = ReadingCache(savedAt: widgetStart.addingTimeInterval(1), isSample: false, items: [])
        app.relaySnapshot = .init(checkedAt: widgetStart.addingTimeInterval(1), sources: [])
        _ = try PhoneCacheAccess.commit(app, at: storage.url, defaults: storage.defaults, generation: generation, now: .now)
        let committed = try XCTUnwrap(PhoneCacheAccess.commit(widget, at: storage.url, defaults: storage.defaults, generation: generation, now: .now))
        XCTAssertEqual(committed.relaySnapshot?.sources.map(\.id), [], "Membership comes from the newer complete read")
        XCTAssertTrue(committed.items.isEmpty)
    }

    func testAWidgetsNewerOwnReadingSurvivesTheAppsLaterEnvelope() throws {
        let storage = try storage()
        let generation = UUID().uuidString
        storage.defaults.set(generation, forKey: PhoneCacheAccess.generationKey)
        var widget = ReadingCache(savedAt: now, isSample: false, items: [])
        widget.relaySnapshot = .init(checkedAt: now, sources: [])
        widget.localSource = local("phone", envelopeAt: now, checked: now, used: 84)
        var app = ReadingCache(savedAt: now.addingTimeInterval(5), isSample: false, items: [])
        app.relaySnapshot = .init(checkedAt: now, sources: [])
        app.localSource = local("phone", envelopeAt: now.addingTimeInterval(5), checked: now.addingTimeInterval(-600), used: 42)
        _ = try PhoneCacheAccess.commit(widget, at: storage.url, defaults: storage.defaults, generation: generation, now: .now)
        let committed = try XCTUnwrap(PhoneCacheAccess.commit(app, at: storage.url, defaults: storage.defaults, generation: generation, now: .now))
        XCTAssertEqual(committed.localSource?.envelope.providers.first?.primaryWindow?.used, 84, "The newer measurement stays")
        XCTAssertEqual(committed.items.first { $0.id == "openrouter" }?.provider.primaryWindow?.used, 84)
        var removed = app
        removed.savedAt = now.addingTimeInterval(10)
        removed.localSource?.envelope.checkedAt = now.addingTimeInterval(10)
        removed.localSource?.envelope.providers = []
        let afterRemoval = try XCTUnwrap(PhoneCacheAccess.commit(removed, at: storage.url, defaults: storage.defaults, generation: generation, now: .now))
        XCTAssertTrue(afterRemoval.localSource?.envelope.providers.isEmpty == true, "A removed key stays removed")
    }

    func testASignOutOnThisIPhoneIsNotUndoneByAnOlderLiveReading() throws {
        let storage = try storage()
        let generation = UUID().uuidString
        storage.defaults.set(generation, forKey: PhoneCacheAccess.generationKey)
        var widget = ReadingCache(savedAt: now, isSample: false, items: [])
        widget.relaySnapshot = .init(checkedAt: now, sources: [])
        widget.localSource = local("phone", envelopeAt: now, checked: now, used: 84)
        var app = ReadingCache(savedAt: now.addingTimeInterval(60), isSample: false, items: [])
        app.relaySnapshot = .init(checkedAt: now, sources: [])
        var signedOut = local("phone", envelopeAt: now.addingTimeInterval(60), checked: now, used: 0)
        signedOut.envelope.providers[0] = RelayProvider(provider: .openrouter, status: .signedOut("The key was refused."), checkedAt: nil)
        app.localSource = signedOut
        _ = try PhoneCacheAccess.commit(widget, at: storage.url, defaults: storage.defaults, generation: generation, now: .now)
        let committed = try XCTUnwrap(PhoneCacheAccess.commit(app, at: storage.url, defaults: storage.defaults, generation: generation, now: .now))
        XCTAssertEqual(committed.localSource?.envelope.providers.first?.state, "signedOut", "A refused credential is not covered by an older live meter")
        XCTAssertFalse(committed.items.contains { $0.id == "openrouter" && $0.provider.isLive })
    }

    func testAWatchPartialReadAdoptsWhatItFoundAndReadsAgainSoon() async throws {
        let storage = try storage()
        var cached = ReadingCache(savedAt: now, isSample: false, items: [])
        cached.relaySnapshot = .init(checkedAt: now, sources: [snapshot("mac", checked: now, used: 42), snapshot("other", checked: now, used: 10)])
        cached = cached.mergingUpdate(cached, now: now)
        try cached.save(to: storage.url)
        let later = now.addingTimeInterval(20 * 60)
        let partial = RelayReadings.cache(from: .init(sources: [
            .init(id: "mac", kind: "mac", label: "Mac", modifiedAt: later, envelope: snapshot("mac", checked: later, used: 84).envelope, needsNewerApp: false),
            .init(id: "other", kind: "mac", label: "Mac", modifiedAt: now, envelope: snapshot("other", checked: now, used: 10).envelope, needsNewerApp: false),
        ], histories: [:]), now: later, membershipAt: now)
        var partialRead = partial
        partialRead.savedAt = now
        let adopted = partialRead
        let shown = await RelayReadings.cache(at: storage.url, maxAge: 15 * 60, budget: 1, now: later, defaults: nil,
                                              readOutcome: { .partial(adopted) })
        XCTAssertEqual(shown?.items.first { $0.sourceID == "mac" }?.provider.primaryWindow?.used, 84, "The newer reading it found is shown")
        let saved = try XCTUnwrap(ReadingCache.load(from: storage.url))
        XCTAssertFalse(RelayReadings.isRecent(saved, maxAge: 15 * 60, now: later), "A partial read doesn't put off the next one")
    }

    func testCommitStillRespectsTheAccountFence() throws {
        let storage = try storage()
        storage.defaults.set("new", forKey: PhoneCacheAccess.generationKey)
        let stale = ReadingCache(savedAt: now, isSample: false, items: [item("claude", checked: now)])
        XCTAssertNil(try PhoneCacheAccess.commit(stale, at: storage.url, defaults: storage.defaults, generation: "old", now: now))
        XCTAssertNil(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))
    }

    func testCommitGivesUpInsteadOfWaitingOnAHeldLock() throws {
        let storage = try storage()
        let started = Date()
        XCTAssertThrowsError(try CacheFileLock.withLock(beside: storage.url) {
            try CacheFileLock.withLock(beside: storage.url, wait: 0.1) { () }
        }) { XCTAssertTrue($0 is CacheFileLock.Busy) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "A held lock costs a writer at most its short wait")
    }

    func testAMoveWithinOneBandReloadsWidgetsFromTheBackground() {
        let previous = ReadingCache(savedAt: now, isSample: false, items: [item("claude", checked: now, used: 42)])
        let baseline = WidgetReloadSchedule.Baseline(cache: previous, at: now)
        let later = now.addingTimeInterval(WidgetReloadSchedule.changeSpacing)
        let moved = ReadingCache(savedAt: later, isSample: false, items: [item("claude", checked: later, used: 61)])
        XCTAssertEqual(moved.reloadSignature, previous.reloadSignature, "42% to 61% stays inside one band")
        XCTAssertTrue(WidgetReloadSchedule.needsReload(moved, since: baseline, at: later, background: true, reloads: 0),
                      "A drawn change reaches the widget")
        let soon = now.addingTimeInterval(60)
        let quick = ReadingCache(savedAt: soon, isSample: false, items: [item("claude", checked: soon, used: 61)])
        XCTAssertFalse(WidgetReloadSchedule.needsReload(quick, since: baseline, at: soon, background: true, reloads: 0),
                       "Changes are coalesced within the spacing")
        XCTAssertFalse(WidgetReloadSchedule.needsReload(moved, since: baseline, at: later, background: true,
                                                        reloads: WidgetReloadSchedule.changeAllowance),
                       "An exhausted allowance leaves room for the reloads before a reading goes stale")
        XCTAssertTrue(WidgetReloadSchedule.needsReload(moved, since: baseline, at: later.addingTimeInterval(3600), background: true, reloads: 0),
                      "The change stays pending and goes out once there is room")
    }

    func testAnUnchangedPercentageStillRenewsAfterTheCheckStep() {
        let previous = ReadingCache(savedAt: now, isSample: false, items: [item("claude", checked: now, used: 42)])
        let baseline = WidgetReloadSchedule.Baseline(cache: previous, at: now)
        let later = now.addingTimeInterval(WidgetReloadSchedule.checkStep)
        let same = ReadingCache(savedAt: later, isSample: false, items: [item("claude", checked: later, used: 42)])
        XCTAssertTrue(WidgetReloadSchedule.needsReload(same, since: baseline, at: later, background: true, reloads: 0))
        let early = now.addingTimeInterval(WidgetReloadSchedule.changeSpacing)
        let sameEarly = ReadingCache(savedAt: early, isSample: false, items: [item("claude", checked: early, used: 42)])
        XCTAssertFalse(WidgetReloadSchedule.needsReload(sameEarly, since: baseline, at: early, background: true, reloads: 0),
                       "A heartbeat with the same numbers doesn't spend a reload")
    }

    func testANamedReadIsCompleteOnlyWhenNoRecordFailed() {
        let source = CloudRelay.Source(id: "a", kind: "mac", label: "Mac", modifiedAt: nil, envelope: nil, needsNewerApp: false)
        XCTAssertFalse(CloudRelay.SourceRead(sources: [], missing: []).isComplete)
        XCTAssertTrue(CloudRelay.SourceRead(sources: [], missing: []).isEmpty)
        XCTAssertFalse(CloudRelay.SourceRead(sources: [source], missing: [], failed: ["b"]).isComplete)
        XCTAssertTrue(CloudRelay.SourceRead(sources: [source], missing: ["b"]).isComplete)
    }
}
