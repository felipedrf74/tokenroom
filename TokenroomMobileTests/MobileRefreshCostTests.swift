import CloudKit
import Observation
import Synchronization
import XCTest
@testable import TokenroomMobile

final class MobileRefreshCostTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach { UserDefaults(suiteName: $0)?.removePersistentDomain(forName: $0) }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let name = "tokenroom.tests.\(Self.self).\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    @MainActor
    private func makeStore(_ defaults: UserDefaults, _ folder: URL, _ reads: MobileRelayReads? = nil, background: Bool = true,
                           active: Bool? = nil, counts: Counts = Counts(),
                           device: @escaping @MainActor @Sendable () -> String? = { nil }) -> MobileStore {
        var effects = MobilePlatformEffects.inert
        effects.applicationIsBackground = { background }
        if let active {
            effects.applicationIsActive = { active }
        }
        effects.reloadWidgets = { counts.add("widgets") }
        effects.deviceIdentifier = device
        effects.sendToWatch = { _ in counts.add("watch") }
        effects.updateLiveActivities = { _, _, _, _ in counts.add("rebuilds") }
        return MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: reads)
    }

    private func mac(checked: Date, used: Double = 42, label: String = "Mac", live: RelayLive? = nil, createdAt: Date? = nil) -> CloudRelay.Contents {
        let provider = RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: "live",
            checkedAt: checked, fetchedAt: checked, primaryWindowID: "weekly",
            windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: now.addingTimeInterval(3 * 86_400))])
        var envelope = RelayEnvelope(producer: "mac", appVersion: "1", checkedAt: checked, providers: [provider])
        envelope.live = live
        return .init(sources: [.init(id: "mac-fixture", kind: "mac", label: label, modifiedAt: checked, envelope: envelope, needsNewerApp: false, createdAt: createdAt)],
                     histories: [:])
    }

    @MainActor
    private func waitUntil(_ limit: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
    }

    @MainActor
    func testAStuckReadIsTriedOnceByNameAndEndsAtTheCeiling() async throws {
        let stuck = Mutex(false)
        let names = Mutex(0)
        let first = mac(checked: now)
        let hang: @Sendable () async throws -> Void = { if stuck.withLock({ $0 }) { try await Task.sleep(for: .seconds(120)) } }
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { try await hang(); return first },
            sources: { _ in names.withLock { $0 += 1 }; try await hang(); return .init(sources: first.sources, missing: []) }))
        await store.refresh(force: true, includeKeys: false, now: now)
        stuck.withLock { $0 = true }
        store.iCloudBudget = 0.5
        let started = ContinuousClock.now
        await store.refresh(force: true, includeKeys: false, now: now.addingTimeInterval(120))
        let took = ContinuousClock.now - started
        XCTAssertEqual(names.withLock { $0 }, 1, "One read by name per pass")
        XCTAssertLessThan(took, .seconds(1), "The whole pass ends at the ceiling")
        guard case .failed = store.relayPhase else { return XCTFail("Nothing answered") }
    }

    @MainActor
    func testAReadByNameThatFailedIsNotRepeated() async throws {
        let stuck = Mutex(false)
        let names = Mutex(0)
        let first = mac(checked: now)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: {
            if stuck.withLock({ $0 }) { try await Task.sleep(for: .seconds(120)) }
            return first
        }, sources: { _ in names.withLock { $0 += 1 }; throw CKError(.networkFailure) }))
        await store.refresh(force: true, includeKeys: false, now: now)
        stuck.withLock { $0 = true }
        store.iCloudBudget = 0.5
        await store.refresh(force: true, includeKeys: false, now: now.addingTimeInterval(120))
        XCTAssertEqual(names.withLock { $0 }, 1)
    }

    @MainActor
    func testASlowAccountCheckCountsAgainstTheSameCeiling() async throws {
        let slow = Mutex(false)
        let first = mac(checked: now)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: {
            if slow.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(750)) }
            return .available
        }, contents: {
            if slow.withLock({ $0 }) { try await Task.sleep(for: .seconds(120)) }
            return first
        }))
        await store.refresh(force: true, includeKeys: false, now: now)
        slow.withLock { $0 = true }
        store.iCloudBudget = 1
        let started = ContinuousClock.now
        await store.refresh(force: true, includeKeys: false, now: now.addingTimeInterval(120))
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(1500))
    }

    @MainActor
    func testAReadByNameShowsAsSoonAsItAnswersWhileTheFullReadIsStuck() async throws {
        let stuck = Mutex(false)
        let first = mac(checked: now)
        let later = now.addingTimeInterval(600)
        let newer = mac(checked: later, used: 77)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: {
            if stuck.withLock({ $0 }) { try await Task.sleep(for: .seconds(120)) }
            return first
        }, sources: { _ in .init(sources: newer.sources, missing: []) }))
        await store.refresh(force: true, includeKeys: false, now: now)
        stuck.withLock { $0 = true }
        store.iCloudBudget = 1
        let pass = Task { await store.refresh(force: true, includeKeys: false, now: later) }
        try await waitUntil { store.reading(id: "claude")?.provider.windows.first?.used == 77 }
        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 77)
        XCTAssertTrue(store.isRefreshing, "Shown before the stuck read gives up")
        await pass.value
        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 77)
        if case .failed = store.relayPhase { XCTFail("iCloud answered by name") }
    }

    @MainActor
    func testAPushAfterTheLiveSessionEndsReadsEverything() async throws {
        let clock = TestClock(now)
        let pushes = Mutex(0)
        let contents = mac(checked: now, live: RelayLive())
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { contents },
            sources: { _ in .init(sources: contents.sources, missing: []) },
            pushContents: { pushes.withLock { $0 += 1 }; return contents },
            requestLive: { _, _, _ in }))
        await store.refresh(force: true, now: now)
        let live = Task { await store.watchLive(clock: { clock.now }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) }) }
        try await waitUntil { store.liveState == .asking }
        _ = await store.refreshForPush(now: now.addingTimeInterval(5))
        XCTAssertEqual(pushes.withLock { $0 }, 0, "While the Usage tab polls the Mac, a push reads only the Mac")
        clock.advance(LiveDemand.session + 1)
        try await waitUntil { store.liveState == .off }
        _ = await store.refreshForPush(now: now.addingTimeInterval(LiveDemand.session + 2))
        XCTAssertEqual(pushes.withLock { $0 }, 1, "Once it stopped polling, a push reads iCloud as usual")
        live.cancel()
        await live.value
    }

    @MainActor
    func testAColdLaunchShowsASavedProviderThatHasNoCheckDate() throws {
        let folder = try makeFolder()
        let provider = RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757",
                                     state: "unreachable", primaryWindowID: nil, windows: [])
        try ReadingCache(savedAt: .now.addingTimeInterval(-60), isSample: false, items: [.init(provider: provider, source: "Mac")])
            .save(to: folder.appendingPathComponent(ReadingCache.fileName))
        XCTAssertEqual(makeStore(makeDefaults(), folder).readings.map(\.id), ["claude"])
    }

    @MainActor
    func testUsageRedrawsAreCountedForAnIdleMinute() async throws {
        for hasMac in [false, true] {
            let clock = TestClock(now)
            let asked = Mutex<(viewer: String, at: Date)?>(nil)
            let base = mac(checked: now, live: RelayLive())
            let empty = CloudRelay.Contents(sources: [], histories: [:])
            let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { hasMac ? base : empty },
                sources: { _ in
                    var answered = base
                    if let ask = asked.withLock({ $0 }) {
                        answered.sources[0].envelope?.live = RelayLive(served: [ask.viewer: ask.at], until: ask.at.addingTimeInterval(150))
                    }
                    return .init(sources: answered.sources, missing: [])
                }, requestLive: { viewer, at, _ in asked.withLock { $0 = (viewer, at) } }))
            await store.refresh(force: true, now: now)
            let wakes = Mutex(0)
            let redraws = Redraws { _ = (store.readings.count, store.liveState) }
            let start = now
            let live = Task {
                await store.watchLive(clock: { clock.now }, sleep: { seconds in
                    guard clock.now.timeIntervalSince(start) < 60 else { try await Task.sleep(for: .seconds(60)); return }
                    clock.advance(seconds)
                    wakes.withLock { $0 += 1 }
                    try await Task.sleep(for: .milliseconds(2))
                })
            }
            if hasMac {
                try await waitUntil(.seconds(2)) { clock.now.timeIntervalSince(start) >= 60 }
                XCTAssertGreaterThanOrEqual(clock.now.timeIntervalSince(start), 60, "Simulated minute elapsed")
                try await Task.sleep(for: .milliseconds(50))
            } else {
                try await Task.sleep(for: .milliseconds(300))
            }
            live.cancel()
            print("METRIC idle minute, \(hasMac ? "live Mac" : "no Mac"): redraws \(redraws.count) wakes \(wakes.withLock { $0 })")
            XCTAssertLessThanOrEqual(redraws.count, hasMac ? 3 : 0, hasMac ? "live Mac" : "no Mac")
            if !hasMac { XCTAssertEqual(wakes.withLock { $0 }, 0, "Nothing to poll without a Mac") }
            await live.value
        }
    }

    @MainActor
    func testAMinuteTickDoesNotDrawUsageTwice() async throws {
        let contents = mac(checked: now)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { contents }))
        await store.refresh(force: true, now: now)
        let redraws = Redraws { _ = store.readings.count }
        store.ageReadings(at: now.addingTimeInterval(3601))
        try await Task.sleep(for: .milliseconds(50))
        print("METRIC extra redraws per tick: \(redraws.count)")
        XCTAssertEqual(redraws.count, 0)
        XCTAssertEqual(store.readings.first?.provider.state, "stale")
    }

    @MainActor
    func testWidgetLockDoesNotBlockUsagePresentation() async throws {
        for held in [false, true] {
            for _ in 0..<4 {
                let folder = try makeFolder()
                let url = folder.appendingPathComponent(ReadingCache.fileName)
                let contents = mac(checked: now)
                let counts = Counts()
                let store = makeStore(makeDefaults(), folder, .init(accountStatus: { .available }, contents: { contents }),
                                      background: false, counts: counts)
                let lock = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
                defer { close(lock) }
                if held { XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0) }
                let start = ContinuousClock.now
                let refresh = Task { await store.refresh(force: true, includeKeys: false, now: now) }
                var previous = start
                var gap = Duration.zero
                var first: Duration?
                repeat {
                    try await Task.sleep(for: .milliseconds(5))
                    let tick = ContinuousClock.now
                    gap = max(gap, tick - previous)
                    previous = tick
                    if first == nil, !store.readings.isEmpty { first = tick - start }
                } while (store.isRefreshing || store.lastRefresh == nil) && previous - start < .seconds(3)
                await refresh.value
                let display = try XCTUnwrap(first)
                print("METRIC widget lock \(held) display \(display) main gap \(gap) finish \(previous - start)")
                XCTAssertLessThan(gap, .milliseconds(250))
                XCTAssertLessThan(display, .milliseconds(250))
                XCTAssertEqual(store.readings.map(\.id), ["claude"])
                XCTAssertEqual(counts["watch"], held ? 0 : 1)
                XCTAssertEqual(counts["rebuilds"], held ? 0 : 1)
                XCTAssertEqual(ReadingCache.load(from: url) == nil, held)
            }
        }
    }

    @MainActor
    func testCacheRetryMergesTheWidgetWriteEvenWhenReleasedDuringTheFinalSave() async throws {
        for delay in [40, 380] {
            let folder = try makeFolder()
            let url = folder.appendingPathComponent(ReadingCache.fileName)
            let defaults = makeDefaults()
            let contents = mac(checked: now)
            let counts = Counts()
            let store = makeStore(defaults, folder, .init(accountStatus: { .available }, contents: { contents }), counts: counts)
            let lock = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
            defer { close(lock) }
            XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
            let refresh = Task { await store.refreshForPush(now: now) }
            try await waitUntil { !store.readings.isEmpty }
            XCTAssertEqual(store.readings.first?.provider.windows.first?.used, 42)
            try await Task.sleep(for: .milliseconds(delay))
            XCTAssertNil(ReadingCache.load(from: url))
            XCTAssertEqual(counts["watch"], 0)
            XCTAssertEqual(counts["widgets"], 0)
            let newer = try XCTUnwrap(mac(checked: now.addingTimeInterval(1), used: 84).sources.first?.envelope?.providers.first)
            try ReadingCache(savedAt: now, isSample: false, items: [.init(provider: newer, source: "Mac")]).save(to: url)
            XCTAssertEqual(flock(lock, LOCK_UN), 0)
            let changed = await refresh.value
            XCTAssertTrue(changed)
            let saved = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
            XCTAssertEqual(saved.cloudReadAt, now)
            XCTAssertEqual(saved.items.first?.provider.windows.first?.used, 84)
            XCTAssertEqual(store.readings.first?.provider.windows.first?.used, 84)
            XCTAssertEqual(counts["watch"], 1)
            XCTAssertEqual(counts["widgets"], 1)
        }
    }

    @MainActor
    func testOnlyTheFinalCodexReadingCanEndAFollowedSessionAfterContention() async throws {
        enum Outcome { case widgetSession, unchanged, cancelled }
        for outcome in [Outcome.widgetSession, .unchanged, .cancelled] {
            let folder = try makeFolder()
            let url = folder.appendingPathComponent(ReadingCache.fileName)
            let defaults = makeDefaults()
            var contents = mac(checked: now)
            contents.sources[0].envelope?.providers[0].id = Provider.openai.rawValue
            let updates = Mutex<[[RelayProvider]]>([])
            var effects = MobilePlatformEffects.inert
            effects.updateLiveActivities = { providers, _, _, _ in updates.withLock { $0.append(providers) } }
            let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
                directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
                sessions: nil, relayReads: .init(accountStatus: { .available }, contents: { [contents] in contents }))
            let lock = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
            defer { close(lock) }
            XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
            let refresh = Task { await store.refresh(force: true, includeKeys: false, now: now) }
            try await waitUntil { !store.readings.isEmpty }
            let previous = now.addingTimeInterval(-60)
            XCTAssertTrue(LiveActivities.removedCodexSession(in: store.readings.map(\.provider), since: previous, now: now))
            XCTAssertTrue(updates.withLock { $0.isEmpty }, "Provisional Usage must not dismiss a followed session")
            if outcome == .widgetSession {
                var newer = try XCTUnwrap(contents.sources.first?.envelope?.providers.first)
                newer.checkedAt = now.addingTimeInterval(1)
                newer.fetchedAt = newer.checkedAt
                newer.windows.append(.init(id: "session", kind: "session", title: "Session", used: 30,
                                           resetsAt: now.addingTimeInterval(3600)))
                try ReadingCache(savedAt: now, isSample: false, items: [.init(provider: newer, source: "Mac")]).save(to: url)
            }
            if outcome == .cancelled { refresh.cancel() }
            XCTAssertEqual(flock(lock, LOCK_UN), 0)
            await refresh.value
            let delivered = updates.withLock { $0 }
            if outcome == .widgetSession {
                XCTAssertEqual(delivered.first?.first?.windows.map(\.id), ["weekly", "session"])
            }
            let dismissals = delivered.map { LiveActivities.removedCodexSession(in: $0, since: previous, now: now) }
            XCTAssertEqual(dismissals, outcome == .cancelled ? [] : [outcome == .unchanged])
        }
    }

    @MainActor
    func testPendingSaveCannotCrossAnAccountOrCredentialChange() async throws {
        for accountChange in [false, true] {
            let folder = try makeFolder()
            let url = folder.appendingPathComponent(ReadingCache.fileName)
            let defaults = makeDefaults()
            let contents = mac(checked: now)
            let counts = Counts()
            let store = makeStore(defaults, folder, .init(accountStatus: { .available }, contents: { contents }), counts: counts)
            let lock = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
            defer { close(lock) }
            XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
            let refresh = Task { await store.refresh(force: true, includeKeys: false, now: now) }
            try await waitUntil { !store.readings.isEmpty }
            XCTAssertEqual(store.readings.map(\.id), ["claude"])
            XCTAssertEqual(flock(lock, LOCK_UN), 0)
            if accountChange {
                PhoneCacheAccess.invalidate(in: defaults)
            } else {
                _ = try PhoneCredentials().begin([.openai], at: url).finish([.openai], at: url)
            }
            await refresh.value
            XCTAssertTrue(ReadingCache.load(from: url)?.items.isEmpty ?? true)
            XCTAssertEqual(counts["rebuilds"], 0)
        }
    }

    @MainActor
    func testAMacOnlyRefreshRebuildsOnce() async throws {
        let counts = Counts()
        let contents = mac(checked: now)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { contents }), counts: counts)
        await store.refresh(force: true, now: now)
        let before = counts["rebuilds"]
        await store.refresh(force: true, now: now.addingTimeInterval(120))
        print("METRIC rebuilds per refresh: first \(before) next \(counts["rebuilds"] - before)")
        XCTAssertEqual(counts["rebuilds"] - before, 1)
    }

    @MainActor
    func testARelaunchKnowsTheMacsItAlreadySaw() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let contents = mac(checked: .now, live: RelayLive())
        await makeStore(defaults, folder, .init(accountStatus: { .available }, contents: { contents })).refresh(force: true)

        let names = Mutex<[[String]]>([])
        let asks = Mutex(0)
        let counts = Counts()
        let store = makeStore(defaults, folder, .init(accountStatus: { .available },
            contents: { try await Task.sleep(for: .seconds(120)); return contents },
            sources: { ids in names.withLock { $0.append(ids) }; return .init(sources: contents.sources, missing: []) },
            requestLive: { _, _, _ in asks.withLock { $0 += 1 } }), background: false, counts: counts)
        store.becameActive()
        print("METRIC saves on activation after a relaunch: \(counts["rebuilds"])")
        XCTAssertEqual(counts["rebuilds"], 0, "Nothing changed since the save")
        let relaunched = makeStore(defaults, folder, .init(accountStatus: { .available },
            contents: { try await Task.sleep(for: .seconds(120)); return contents },
            sources: { ids in names.withLock { $0.append(ids) }; return .init(sources: contents.sources, missing: []) },
            requestLive: { _, _, _ in asks.withLock { $0 += 1 } }))
        relaunched.iCloudBudget = 0.5
        await relaunched.refresh(force: true, includeKeys: false)
        print("METRIC reads by name on a cold launch: \(names.withLock { $0 })")
        XCTAssertEqual(names.withLock { $0 }, [["mac-fixture"]], "A cold launch can read the known Mac by name")
        let again = makeStore(defaults, folder, .init(accountStatus: { .available }, contents: { contents },
            sources: { _ in .init(sources: contents.sources, missing: []) }, requestLive: { _, _, _ in asks.withLock { $0 += 1 } }))
        let live = Task { await again.watchLive(sleep: { _ in try await Task.sleep(for: .seconds(60)) }) }
        try await waitUntil(.seconds(1)) { asks.withLock { $0 } > 0 }
        XCTAssertEqual(asks.withLock { $0 }, 1, "The Mac is asked before the first full read")
        live.cancel()
        await live.value
    }

    @MainActor
    func testARelaunchTrustsTheSubscriptionsItVerified() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let writes = Mutex<[[String]]>([])
        let account = Mutex("first")
        let contents = Mutex(mac(checked: now))
        let device = Mutex("phone")
        func launch(at date: Date, _ change: (MobileStore) -> Void = { _ in }) async -> Int {
            let before = writes.withLock { $0.count }
            let store = makeStore(defaults, folder, .init(accountStatus: { .available }, contents: { contents.withLock { $0 } },
                ensureSubscriptions: { keys in writes.withLock { $0.append(keys) }; return true },
                accountFingerprint: { account.withLock { $0 } }), device: { device.withLock { $0 } })
            await store.refresh(force: true, now: date)
            change(store)
            return writes.withLock { $0.count } - before
        }
        let start = Date.now
        var counts = [await launch(at: start), await launch(at: start.addingTimeInterval(60)), await launch(at: start.addingTimeInterval(12 * 3_600))]
        print("METRIC subscription installs on three launches: \(counts)")
        XCTAssertEqual(counts, [1, 0, 0])
        account.withLock { $0 = "second" }
        counts = [await launch(at: start.addingTimeInterval(13 * 3_600)), await launch(at: start.addingTimeInterval(13 * 3_600 + 60))]
        XCTAssertEqual(counts, [1, 0], "Another account has its own subscriptions")
        device.withLock { $0 = "restored phone" }
        counts = [await launch(at: start.addingTimeInterval(13 * 3_600 + 120)), await launch(at: start.addingTimeInterval(13 * 3_600 + 180))]
        XCTAssertEqual(counts, [1, 0], "A backup restored to another iPhone")
        counts = [await launch(at: start.addingTimeInterval(13 * 3_600 + 120 + 86_400)), await launch(at: start.addingTimeInterval(13 * 3_600 + 120 - 60))]
        XCTAssertEqual(counts, [1, 1], "Written again after a day, and when the clock moved back")
        let kept = contents.withLock { $0 }
        contents.withLock { $0 = .init(sources: [], histories: [:]) }
        let whenEmpty = await launch(at: start.addingTimeInterval(13 * 3_600 + 180))
        contents.withLock { $0 = kept }
        XCTAssertEqual(whenEmpty, 1, "An empty zone may have been deleted with its subscriptions")
    }

    @MainActor
    func testSubscriptionsReinstallWhenEverySourceIsNewerThanLastVerification() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let installs = Mutex(0)
        let day1 = now
        let originalCreated = day1.addingTimeInterval(-3_600)
        let current = Mutex(mac(checked: day1, createdAt: originalCreated))
        let reads = MobileRelayReads(
            accountStatus: { .available },
            contents: { current.withLock { $0 } },
            ensureSubscriptions: { _ in installs.withLock { $0 += 1 }; return true },
            accountFingerprint: { "acct-1" }
        )

        await makeStore(defaults, folder, reads, device: { "phone" }).refresh(force: true, now: day1)
        XCTAssertEqual(installs.withLock { $0 }, 1)

        current.withLock { $0 = mac(checked: day1.addingTimeInterval(600), used: 50, createdAt: originalCreated) }
        await makeStore(defaults, folder, reads, device: { "phone" }).refresh(force: true, now: day1.addingTimeInterval(600))
        XCTAssertEqual(installs.withLock { $0 }, 1, "Ordinary relaunch with same source creation date does not rewrite subscriptions")

        let recreatedAt = day1.addingTimeInterval(1_800)
        let afterRecreation = day1.addingTimeInterval(3_600)
        current.withLock { $0 = mac(checked: afterRecreation, used: 55, createdAt: recreatedAt) }
        await makeStore(defaults, folder, reads, device: { "phone" }).refresh(force: true, now: afterRecreation)
        XCTAssertEqual(installs.withLock { $0 }, 2, "Every source newer than verification triggers immediate reinstall")

        let ordinaryLater = afterRecreation.addingTimeInterval(1_800)
        current.withLock { $0 = mac(checked: ordinaryLater, used: 60, createdAt: recreatedAt) }
        await makeStore(defaults, folder, reads, device: { "phone" }).refresh(force: true, now: ordinaryLater)
        XCTAssertEqual(installs.withLock { $0 }, 2, "Relaunch after reinstall trusts the new verification")

        let extraSourceTime = ordinaryLater.addingTimeInterval(600)
        var twoMacs = mac(checked: extraSourceTime, used: 62, createdAt: recreatedAt)
        var addedMac = twoMacs.sources[0]
        addedMac.id = "mac-second"
        addedMac.createdAt = extraSourceTime
        twoMacs.sources.append(addedMac)
        current.withLock { $0 = twoMacs }
        await makeStore(defaults, folder, reads, device: { "phone" }).refresh(force: true, now: extraSourceTime)
        XCTAssertEqual(installs.withLock { $0 }, 2, "Adding a second Mac while an older one remains does not trigger a rewrite")

        let nextDay = afterRecreation.addingTimeInterval(86_400)
        current.withLock { $0 = mac(checked: nextDay, used: 65, createdAt: recreatedAt) }
        await makeStore(defaults, folder, reads, device: { "phone" }).refresh(force: true, now: nextDay)
        XCTAssertEqual(installs.withLock { $0 }, 3, "Subscriptions are verified again after one day")
    }

    @MainActor
    func testSubscriptionsReinstallAfterLiveProcessSeesZoneDeletion() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let installs = Mutex(0)
        let deleted = Mutex(false)
        let start = now
        let liveMac = mac(checked: start, createdAt: start.addingTimeInterval(-3_600))
        let store = makeStore(defaults, folder, MobileRelayReads(
            accountStatus: { .available },
            contents: {
                if deleted.withLock({ $0 }) {
                    return CloudRelay.Contents(sources: [], histories: [:], deletedByUser: true)
                }
                return liveMac
            },
            ensureSubscriptions: { _ in installs.withLock { $0 += 1 }; return true },
            accountFingerprint: { "acct-1" }
        ), device: { "phone" })

        await store.refresh(force: true, now: start)
        XCTAssertEqual(installs.withLock { $0 }, 1)

        deleted.withLock { $0 = true }
        await store.refresh(force: true, now: start.addingTimeInterval(120))
        guard case .failed = store.relayPhase else { return XCTFail("Expected paused failure") }

        deleted.withLock { $0 = false }
        let returnedAt = start.addingTimeInterval(240)
        await store.refresh(force: true, now: returnedAt)
        XCTAssertEqual(store.relayPhase, .ready)
        XCTAssertEqual(installs.withLock { $0 }, 2, "Live process reinstalls subscriptions immediately when zone returns after deletion")

        await store.refresh(force: true, now: returnedAt.addingTimeInterval(12 * 3_600))
        XCTAssertEqual(installs.withLock { $0 }, 2, "Live process does not rewrite within a day")

        await store.refresh(force: true, now: returnedAt.addingTimeInterval(86_400))
        XCTAssertEqual(installs.withLock { $0 }, 3, "Live process verifies subscriptions again after a day")
    }

    @MainActor
    func testSubscriptionsAreInstalledOncePerDisappearanceAndNeverForAnAbsentRecord() async throws {
        let recreated: TimeInterval = 9 * 60
        func contents(_ step: Int, created: TimeInterval = -3_600, preferences: AlertPreferences? = nil) -> CloudRelay.Contents {
            var contents = mac(checked: now.addingTimeInterval(Double(step) * 120), createdAt: now.addingTimeInterval(created))
            contents.alertPreferences = preferences
            return contents
        }
        let empty = CloudRelay.Contents(sources: [], histories: [:])
        var changed = AlertPreferences()
        changed.thresholds = [95]
        changed.updatedAt = now.addingTimeInterval(-86_400)
        let own = "phone-fixture"

        func installs(preferences: AlertPreferences? = nil, clock: (Int) -> TimeInterval = { _ in 0 },
                      _ contents: (Int) -> CloudRelay.Contents) async throws -> [Int] {
            let defaults = makeDefaults()
            let folder = try makeFolder()
            defaults.set(own, forKey: MobileStore.Keys.sourceID)
            defaults.set(true, forKey: MobileStore.Keys.alertPreferencesShared)
            if let preferences { defaults.set(try JSONEncoder().encode(preferences), forKey: MobileStore.Keys.alertPreferences) }
            let writes = Mutex(0)
            let served = Mutex(empty)
            let reads = MobileRelayReads(accountStatus: { .available }, contents: { served.withLock { $0 } },
                ensureSubscriptions: { _ in writes.withLock { $0 += 1 }; return true }, accountFingerprint: { "acct-1" })
            func refresh(_ store: MobileStore, _ step: Int) async {
                served.withLock { $0 = contents(step) }
                await store.refresh(force: true, now: now.addingTimeInterval(Double(step) * 120 + clock(step)))
            }
            let running = makeStore(defaults, folder, reads, device: { "phone" })
            for step in 0..<10 { await refresh(running, step) }
            let whileOpen = writes.withLock { $0 }
            for step in 10..<13 { await refresh(makeStore(defaults, folder, reads, device: { "phone" }), step) }
            return [whileOpen, writes.withLock { $0 } - whileOpen]
        }

        let deletedAt = 4
        let counts: [(String, [Int], [Int])] = [
            ("default preferences", try await installs { contents($0) }, [1, 0]),
            ("changed preferences", try await installs(preferences: changed) { contents($0, preferences: changed) }, [1, 0]),
            ("no source yet", try await installs { _ in empty }, [1, 0]),
            ("first Mac arrives", try await installs { $0 < deletedAt ? empty : contents($0, created: recreated) }, [1, 0]),
            ("no Mac", try await installs { step in
                var phone = contents(step)
                phone.sources[0].id = own
                phone.sources[0].kind = "iphone"
                return phone
            }, [1, 0]),
            ("deletion elsewhere", try await installs { contents($0, created: $0 < 5 ? -3_600 : recreated) }, [2, 0]),
            ("deletion elsewhere while closed", try await installs { contents($0, created: $0 < 10 ? -3_600 : 19 * 60) }, [1, 1]),
            ("deletion seen live", try await installs {
                $0 == deletedAt ? CloudRelay.Contents(sources: [], histories: [:], deletedByUser: true)
                    : contents($0, created: $0 < deletedAt ? -3_600 : recreated)
            }, [2, 0]),
            ("left empty after a deletion", try await installs { $0 < deletedAt ? contents($0) : empty }, [2, 0]),
            ("emptied while closed", try await installs { $0 < 10 ? contents($0) : empty }, [1, 1]),
            ("preferences record gone", try await installs(preferences: changed) {
                contents($0, preferences: $0 < deletedAt ? changed : nil)
            }, [2, 0]),
            ("clock ahead, then corrected", try await installs(clock: { $0 < 5 ? 3 * 86_400 : 0 }) { contents($0) }, [2, 0]),
            ("clock ahead, deletion elsewhere", try await installs(clock: { _ in 3 * 86_400 }) {
                contents($0, created: $0 < 5 ? -3_600 : recreated)
            }, [2, 0]),
            ("clock behind", try await installs(clock: { _ in -5 * 3_600 }) { contents($0) }, [1, 0]),
        ]
        for (name, count, expected) in counts {
            print("METRIC installs over 10 refreshes, 3 launches, \(name): \(count)")
            XCTAssertEqual(count, expected, name)
        }
    }

    @MainActor
    func testARefreshDecodesTheSavedReadingsOncePerRebuild() async throws {
        let counts = Counts()
        let contents = Mutex(mac(checked: now))
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { contents.withLock { $0 } }), counts: counts)
        store.readCache = { url, defaults in
            counts.add("decodes")
            return PhoneCacheAccess.load(at: url, defaults: defaults)
        }
        await store.refresh(force: true, now: now)
        let first = counts["decodes"]
        await store.refresh(force: true, now: now.addingTimeInterval(120))
        let second = counts["decodes"] - first
        contents.withLock { $0 = mac(checked: now.addingTimeInterval(240), used: 50) }
        await store.refresh(force: true, now: now.addingTimeInterval(240))
        print("METRIC saved readings decoded per refresh: first \(first) unchanged \(second) changed \(counts["decodes"] - first - second)")
        XCTAssertEqual(second, 1)
        XCTAssertEqual(counts["decodes"] - first - second, 1)
    }

    @MainActor
    func testWidgetReloadsWaitWhileTheAppIsOnScreen() async throws {
        let counts = Counts()
        let contents = Mutex(mac(checked: now))
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { contents.withLock { $0 } }),
                              background: false, counts: counts)
        await store.refresh(force: true, now: now)
        let first = counts["widgets"]
        for step in 1...10 {
            let at = now.addingTimeInterval(Double(step) * 120)
            contents.withLock { $0 = mac(checked: at, used: 42 + Double(step) * 2) }
            await store.refresh(force: true, now: at)
        }
        let onScreen = counts["widgets"] - first
        await store.scheduleBackgroundRefresh(now: now.addingTimeInterval(1_300))
        print("METRIC widget reloads for ten changes on screen: \(onScreen) and on leaving \(counts["widgets"] - first - onScreen)")
        XCTAssertEqual(onScreen, 3, "Only when the widgets fall five minutes behind")
        XCTAssertEqual(counts["widgets"] - first, 4, "What is still held is asked for once on leaving")
    }

    @MainActor
    func testWidgetReloadsDoNotHoldWhenInactiveOrOnImportantChangesAndFlushOnTerminate() async throws {
        let inactiveCounts = Counts()
        let inactiveContents = Mutex(mac(checked: now, used: 42))
        let inactiveStore = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { inactiveContents.withLock { $0 } }),
                                      background: false, active: false, counts: inactiveCounts)
        await inactiveStore.refresh(force: true, now: now)
        let afterInitialInactive = inactiveCounts["widgets"]
        let inactiveLater = now.addingTimeInterval(120)
        inactiveContents.withLock { $0 = mac(checked: inactiveLater, used: 44) }
        await inactiveStore.refresh(force: true, now: inactiveLater)
        XCTAssertEqual(inactiveCounts["widgets"], afterInitialInactive + 1, "Inactive app must not hold widget reloads")

        let counts = Counts()
        let contents = Mutex(mac(checked: now, used: 42))
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { contents.withLock { $0 } }),
                              background: false, active: true, counts: counts)
        await store.refresh(force: true, now: now)
        var expected = counts["widgets"]

        let limitAt = now.addingTimeInterval(120)
        contents.withLock { $0 = mac(checked: limitAt, used: 100) }
        await store.refresh(force: true, now: limitAt)
        expected += 1
        XCTAssertEqual(counts["widgets"], expected, "Limit reached must reload widgets immediately")

        let staleAt = limitAt.addingTimeInterval(120)
        var stale = mac(checked: staleAt, used: 100)
        stale.sources[0].envelope?.providers[0].state = "stale"
        stale.sources[0].envelope?.providers[0].checkedAt = limitAt
        contents.withLock { $0 = stale }
        await store.refresh(force: true, now: staleAt)
        expected += 1
        XCTAssertEqual(counts["widgets"], expected, "Stale reading must reload widgets immediately")

        let removedAt = staleAt.addingTimeInterval(120)
        contents.withLock { $0 = .init(sources: [], histories: [:]) }
        await store.refresh(force: true, now: removedAt)
        expected += 1
        XCTAssertEqual(counts["widgets"], expected, "Removed provider must reload widgets immediately")

        let restoredAt = removedAt.addingTimeInterval(120)
        contents.withLock { $0 = mac(checked: restoredAt, used: 40) }
        await store.refresh(force: true, now: restoredAt)
        expected += 1
        XCTAssertEqual(counts["widgets"], expected, "Added provider must reload widgets immediately")

        let heldAt = restoredAt.addingTimeInterval(120)
        contents.withLock { $0 = mac(checked: heldAt, used: 44) }
        await store.refresh(force: true, now: heldAt)
        XCTAssertEqual(counts["widgets"], expected, "Routine change while active is held")

        let center = NotificationCenter()
        let delegate = MobileAppDelegate(store: store, notificationCenter: center)
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        expected += 1
        XCTAssertEqual(counts["widgets"], expected, "Resigning active flushes held widget reload")

        let heldBeforeKillAt = heldAt.addingTimeInterval(120)
        contents.withLock { $0 = mac(checked: heldBeforeKillAt, used: 48) }
        await store.refresh(force: true, now: heldBeforeKillAt)
        XCTAssertEqual(counts["widgets"], expected, "Routine change while active is held again")

        (delegate as UIApplicationDelegate).applicationWillTerminate?(UIApplication.shared)
        expected += 1
        XCTAssertEqual(counts["widgets"], expected, "App termination flushes held widget reload")
    }

    @MainActor
    func testReadingsAtEarlierDateReflectsClockStepBack() async throws {
        let checked = now
        let initial = mac(checked: checked)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(accountStatus: { .available }, contents: { initial }))
        await store.refresh(force: true, now: checked)

        let ahead = checked.addingTimeInterval(2 * 3_600)
        store.ageReadings(at: ahead)
        XCTAssertEqual(store.readings.first?.provider.state, "stale")

        let back = checked.addingTimeInterval(300)
        XCTAssertEqual(store.readings(at: back).first?.provider.state, "live",
                       "readings(at:) must honor an earlier date after the clock steps back")
        XCTAssertEqual(store.reading(id: "claude", at: back)?.provider.state, "live",
                       "reading(id:at:) must honor an earlier date after the clock steps back")

        store.ageReadings(at: back)
        XCTAssertEqual(store.readings.first?.provider.state, "live",
                       "ageReadings(at:) with an earlier date restores live presentation")
    }

    private static func stallMainThread(for duration: TimeInterval) {
        let entered = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            entered.signal()
            Thread.sleep(forTimeInterval: duration)
        }
        entered.wait()
    }

    @MainActor
    func testReadRelayStartsNoCloudKitCallWhenNoBudgetRemains() async throws {
        let first = mac(checked: now)
        let stallAccount = Mutex(false)
        let contentsCalls = Mutex(0)
        let sourceCalls = Mutex(0)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(
            accountStatus: {
                if stallAccount.withLock({ $0 }) {
                    Self.stallMainThread(for: 0.15)
                }
                return .available
            },
            contents: {
                if stallAccount.withLock({ $0 }) { contentsCalls.withLock { $0 += 1 } }
                return first
            },
            sources: { _ in
                if stallAccount.withLock({ $0 }) { sourceCalls.withLock { $0 += 1 } }
                return .init(sources: first.sources, missing: [])
            }
        ))
        await store.refresh(force: true, includeKeys: false, now: now)

        stallAccount.withLock { $0 = true }
        store.iCloudBudget = 0.05
        await store.refresh(force: true, includeKeys: false, now: now.addingTimeInterval(120))
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(contentsCalls.withLock { $0 }, 0, "Must not start contents read when no budget remains")
        XCTAssertEqual(sourceCalls.withLock { $0 }, 0, "Must not start hedged source read when no budget remains")
        guard case .failed = store.relayPhase else { return XCTFail("Expected timeout failure when budget ran out") }

        let zeroAccountCalls = Mutex(0)
        let zeroContentsCalls = Mutex(0)
        let zeroStore = makeStore(makeDefaults(), try makeFolder(), .init(
            accountStatus: { zeroAccountCalls.withLock { $0 += 1 }; return .available },
            contents: { zeroContentsCalls.withLock { $0 += 1 }; return first }
        ))
        zeroStore.iCloudBudget = 0
        await zeroStore.refresh(force: true, includeKeys: false, now: now)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(zeroAccountCalls.withLock { $0 }, 0, "Must not start accountStatus when budget is zero")
        XCTAssertEqual(zeroContentsCalls.withLock { $0 }, 0, "Must not start contents when budget is zero")
    }

    @MainActor
    func testAdoptLiveRebuildsWhenMacLabelChangesWithSameEnvelope() async throws {
        let start = now
        let initial = mac(checked: start, used: 42, label: "Old Mac", live: RelayLive())
        let renamed = mac(checked: start, used: 42, label: "Studio Mac", live: RelayLive())
        let current = Mutex(initial)
        let watchSent = Mutex<[String]>([])
        let defaults = makeDefaults()
        let folder = try makeFolder()
        var effects = MobilePlatformEffects.inert
        effects.applicationIsBackground = { true }
        effects.sendToWatch = { cache in
            if let source = cache.items.first?.source {
                watchSent.withLock { $0.append(source) }
            }
        }
        let reads = MobileRelayReads(
            accountStatus: { .available },
            contents: { current.withLock { $0 } },
            sources: { _ in .init(sources: current.withLock { $0 }.sources, missing: []) },
            liveSources: { _ in .init(sources: current.withLock { $0 }.sources, missing: []) },
            requestLive: { _, _, _ in }
        )
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
                                directory: folder, connectOnIPhone: false, platformEffects: effects,
                                launchDefaults: defaults, sessions: nil, relayReads: reads)

        await store.refresh(force: true, includeKeys: false, now: start)
        XCTAssertEqual(store.reading(id: "claude")?.source, "Old Mac")
        XCTAssertEqual(watchSent.withLock { $0 }, ["Old Mac"])

        current.withLock { $0 = renamed }
        let live = Task {
            await store.watchLive(clock: { start.addingTimeInterval(5) }, sleep: { _ in
                try await Task.sleep(for: .seconds(60))
            })
        }
        try await waitUntil(.seconds(1)) { store.reading(id: "claude")?.source == "Studio Mac" }
        live.cancel()
        await live.value

        XCTAssertEqual(store.reading(id: "claude")?.source, "Studio Mac", "Renamed Mac must update on screen even when the envelope is unchanged")
        XCTAssertEqual(watchSent.withLock { $0 }.last, "Studio Mac", "Renamed Mac label must also reach the Watch")
    }

    @MainActor
    func testQuickLeaveAndReturnDoesNotLeaveWatchLiveOff() async throws {
        let start = now
        let base = mac(checked: start, live: RelayLive())
        let visit1Sleeping = TestGate()
        let visit1Release = TestGate()
        let readCalls = Mutex(0)
        let requestCalls = Mutex(0)
        let releaseCalls = Mutex(0)
        let store = makeStore(makeDefaults(), try makeFolder(), .init(
            accountStatus: { .available },
            contents: { base },
            liveSources: { _ in
                readCalls.withLock { $0 += 1 }
                return .init(sources: base.sources, missing: [])
            },
            requestLive: { _, _, _ in requestCalls.withLock { $0 += 1 } },
            releaseLive: { _, _ in releaseCalls.withLock { $0 += 1 } }
        ))
        await store.refresh(force: true, includeKeys: false, now: start)

        let visit1 = Task {
            await store.watchLive(clock: { start }, sleep: { _ in
                await visit1Sleeping.open()
                await visit1Release.wait()
                throw CancellationError()
            })
        }
        await visit1Sleeping.wait()

        visit1.cancel()
        let visit2 = Task {
            await store.watchLive(clock: { start.addingTimeInterval(0.1) }, sleep: { _ in
                try await Task.sleep(for: .seconds(60))
            })
        }
        try await Task.sleep(for: .milliseconds(30))
        await visit1Release.open()
        await visit1.value

        try await waitUntil(.seconds(2)) { store.liveState == .asking && readCalls.withLock { $0 } >= 2 }
        XCTAssertEqual(store.liveState, .asking, "Quick leave and return must keep live updates active for the new visit")
        XCTAssertGreaterThanOrEqual(requestCalls.withLock { $0 }, 2, "New visit must issue its own live demand")
        XCTAssertEqual(releaseCalls.withLock { $0 }, 0, "Superseded visit must not release the new visit's live demand")

        visit2.cancel()
        await visit2.value
        try await waitUntil(.seconds(1)) { releaseCalls.withLock { $0 } == 1 }
        XCTAssertEqual(store.liveState, .off, "Leaving the active visit turns live updates off")
        XCTAssertEqual(releaseCalls.withLock { $0 }, 1, "Leaving the active visit releases live demand once")
    }

    @MainActor
    func testNewsIsDecodedOnceWhenAskedForAndItsReaderOnlyWhenOpened() async throws {
        let counts = Counts()
        let defaults = makeDefaults()
        defaults.set(3, forKey: MobileNews.unseenKey)
        let newsDefaults = makeDefaults()
        let start = Date.now
        newsDefaults.set(start.addingTimeInterval(-3_600).timeIntervalSince1970, forKey: NewsStore.Keys.seenAt)
        let item = FeedItem(id: "a", title: "A", link: nil, published: start.addingTimeInterval(-60), source: "OpenAI", sourceID: "openai-news")
        let news = MobileNews(defaults: defaults, readCache: {
            counts.add(pthread_main_np() != 0 ? "main" : "off main")
            return NewsCache(items: ["openai-news": [item]])
        }, makeStore: { cache in
            NewsStore(defaults: newsDefaults, directory: nil, initialCache: cache, fetch: { .init(cache: $0.cache, newModels: []) }, notify: { _, _, _ in })
        }, makeLibrary: { counts.add("library"); return NewsLibrary(directory: nil) },
        makeSkills: { counts.add("skills"); return SkillsStore(fetch: { _ in .unreachable }) })
        print("METRIC News, library and Skills decoded at launch: \(counts["main"] + counts["off main"] + counts["library"] + counts["skills"])")
        XCTAssertEqual(news.unseenCount, 3, "The badge is known before News is read")
        XCTAssertNil(news.store)
        async let one = news.load()
        async let two = news.load()
        let stores = await (one, two)
        XCTAssertTrue(stores.0 === stores.1)
        XCTAssertEqual(counts["off main"], 1)
        XCTAssertEqual(counts["main"], 0)
        XCTAssertEqual(counts["library"] + counts["skills"], 0)
        XCTAssertEqual(news.unseenCount, 1)
        XCTAssertEqual(defaults.integer(forKey: MobileNews.unseenKey), 1)
        await news.openReader()
        let reader = try XCTUnwrap(news.reader)
        await news.openReader()
        XCTAssertTrue(news.reader?.library === reader.library, "Leaving News and coming back keeps the same reader")
        XCTAssertEqual(counts["library"], 1)
        XCTAssertEqual(counts["skills"], 1)
        XCTAssertTrue(reader.store === stores.0)

        let badge = withObservationTracking {
            news.unseenCount
        } onChange: { counts.add("badge") }
        withObservationTracking {
            news.rememberUnseen(badge)
        } onChange: { counts.add("recount") }
        reader.store.beginVisit()
        XCTAssertEqual(counts["badge"], 1, "Opening News invalidates the displayed count")
        XCTAssertEqual(counts["recount"], 0, "Saving the observed count must not read the feed again")
        let updated = news.unseenCount
        XCTAssertEqual(updated, 0)
        news.rememberUnseen(updated)
        XCTAssertEqual(defaults.integer(forKey: MobileNews.unseenKey), 0)
    }
}

final class Counts: Sendable {
    private let counts = Mutex<[String: Int]>([:])
    func add(_ name: String) { counts.withLock { $0[name, default: 0] += 1 } }
    subscript(_ name: String) -> Int { counts.withLock { $0[name] ?? 0 } }
}

private final class TestClock: Sendable {
    private let date: Mutex<Date>
    init(_ start: Date) { date = Mutex(start) }
    var now: Date { date.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

@MainActor
private final class Redraws {
    private(set) var count = 0
    private let read: () -> Void

    init(_ read: @escaping () -> Void) {
        self.read = read
        arm()
    }

    private func arm() {
        withObservationTracking(read) { [weak self] in
            Task { @MainActor in
                self?.count += 1
                self?.arm()
            }
        }
    }
}

private actor TestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}
