import Synchronization
import XCTest
@testable import Tokenroom

final class UsageActivityTests: XCTestCase {
    private var folders: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        suites.forEach(TestDefaults.remove)
        suites = []
        super.tearDown()
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func makeDefaults() -> UserDefaults {
        let name = "tokenroom.tests.activity.\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    func testAFileWrittenByACodingToolIsNoticedWithinASecond() throws {
        let codex = try makeFolder()
        let claude = try makeFolder()
        let seen = Mutex<[(Date, Set<Provider>)]>([])
        let watcher = UsageActivityWatcher(routes: [.init(folder: claude, provider: .claude), .init(folder: codex, provider: .openai)], latency: 0.02) { providers, _ in
            seen.withLock { $0.append((Date(), providers)) }
        }
        watcher.start()
        defer { watcher.stop() }
        XCTAssertTrue(watcher.isWatching)
        Thread.sleep(forTimeInterval: 0.08)
        seen.withLock { $0 = [] }

        let day = codex.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let wrote = Date()
        try Data("{}\n".utf8).write(to: day.appendingPathComponent("rollout.jsonl"))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !seen.withLock({ $0.contains { $0.1.contains(.openai) } }) { Thread.sleep(forTimeInterval: 0.02) }
        let codexSeen = try XCTUnwrap(seen.withLock { $0.first { $0.1.contains(.openai) } })
        XCTAssertLessThan(codexSeen.0.timeIntervalSince(wrote), 1, "Codex activity reaches Tokenroom within a second")
        XCTAssertFalse(codexSeen.1.contains(.claude))

        let claudeWrote = Date()
        try Data("{}".utf8).write(to: claude.appendingPathComponent("claude-rate-limits.json"))
        while Date() < claudeWrote.addingTimeInterval(5), !seen.withLock({ $0.contains { $0.1.contains(.claude) } }) { Thread.sleep(forTimeInterval: 0.02) }
        let claudeSeen = try XCTUnwrap(seen.withLock { $0.first { $0.1.contains(.claude) } })
        XCTAssertLessThan(claudeSeen.0.timeIntervalSince(claudeWrote), 1)
        print("activity-latency codex=\(String(format: "%.3f", codexSeen.0.timeIntervalSince(wrote)))s claude=\(String(format: "%.3f", claudeSeen.0.timeIntervalSince(claudeWrote)))s")
    }

    func testAFolderWhoseOnlyAncestorIsTheHomeFolderIsSkipped() {
        let missing = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tokenroom-missing-\(UUID().uuidString)/sessions")
        let watcher = UsageActivityWatcher(routes: [.init(folder: missing, provider: .openai)]) { _, _ in }
        watcher.start()
        XCTAssertFalse(watcher.isWatching)
    }

    @MainActor
    func testCodingOnTheMacReachesICloudInSecondsWhileTheIPhoneWatches() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let codex = try makeFolder()
        let cache = try makeFolder()
        let cloud = DemandCloud()
        let asked = Date()
        cloud.demand = LiveDemand(viewers: ["phone": .init(requestedAt: asked, until: asked.addingTimeInterval(150))])
        let calls = ActivityCalls()
        let store = QuotaStore(settings: AppSettings(defaults: defaults),
                               clients: [CountingClient(provider: .openai, calls: calls)],
                               cache: SnapshotCache(directory: cache), relay: RelayPublisher(defaults: defaults, cloud: cloud))
        store.activityFloor = 2
        store.activityDelay = 0.02
        store.activityWatchLatency = 0.02
        store.codexSessions = codex
        store.codexAccount = { nil }
        let callsTheFloorAllows = Mutex(0)
        let sharingOffset = Mutex<TimeInterval>(0)
        let floorNapRelease = AsyncTestGate()
        let waitingOnFloor = Mutex(false)
        store.activityClock = { Date().addingTimeInterval(calls.count < callsTheFloorAllows.withLock { $0 } ? 3 : 0) }
        store.activitySleep = { seconds in
            if seconds >= 0.5 {
                waitingOnFloor.withLock { $0 = true }
                try await floorNapRelease.waitCancellable()
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        store.sharingClock = { Date().addingTimeInterval(sharingOffset.withLock { $0 }) }
        store.waitBeforeSharing = { delay in
            sharingOffset.withLock { $0 += delay + 0.1 }
            await Task.yield()
        }
        let poll = SteppedPoll()
        store.waitForDemandPoll = { try await poll.wait($0) }
        store.startDemandWatch()
        store.startActivityWatch(routes: [.init(folder: codex, provider: .openai)])
        defer { store.stop(); floorNapRelease.open() }
        poll.step()
        var deadline = Date().addingTimeInterval(5)
        while Date() < deadline, calls.count < 1 || cloud.sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let untilTheFileStreamSeesWrites = Duration.milliseconds(150)
        try await Task.sleep(for: untilTheFileStreamSeesWrites)
        let before = cloud.sent.count
        let callsBefore = calls.count

        let wrote = Date()
        try Data("{\"type\":\"event_msg\"}\n".utf8).write(to: codex.appendingPathComponent("rollout.jsonl"))
        callsTheFloorAllows.withLock { $0 = callsBefore + 1 }
        deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !cloud.sent.dropFirst(before).contains(where: { ($0.envelope.providers.first?.checkedAt ?? .distantPast) >= wrote }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let sent = try XCTUnwrap(cloud.sent.dropFirst(before).first { ($0.envelope.providers.first?.checkedAt ?? .distantPast) >= wrote })
        let latency = sent.at.timeIntervalSince(wrote)
        print("activity-to-icloud latency=\(String(format: "%.3f", latency))s")
        XCTAssertLessThan(latency, 3, "A Codex turn on the Mac is in iCloud within seconds, not at the next 10-minute check")
        XCTAssertEqual(calls.count, callsBefore + 1)

        waitingOnFloor.withLock { $0 = false }
        for _ in 0..<5 {
            store.noteActivity([.openai])
            await Task.yield()
        }
        deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !waitingOnFloor.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(waitingOnFloor.withLock { $0 })
        XCTAssertEqual(calls.count, callsBefore + 1, "A busy session doesn't call the provider more than once per floor")
        callsTheFloorAllows.withLock { $0 = callsBefore + 2 }
        floorNapRelease.open()
        deadline = Date().addingTimeInterval(3)
        while Date() < deadline, calls.count < callsBefore + 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(calls.count, callsBefore + 2, "and the last change still gets its check once the floor passes")
    }
}

extension UsageActivityTests {
    private func tokenCount(at date: Date, used: Double, minutes: Int = 10_080, plan: String = "pro", limit: String = "codex") -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: date)
        return #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"\#(limit)","primary":{"used_percent":\#(used),"window_minutes":\#(minutes),"resets_at":\#(Int(date.timeIntervalSince1970) + 86_400)},"secondary":null,"plan_type":"\#(plan)"}}}"#
    }

    private func session(_ lines: [String], account: String = "acct-test") -> Data {
        let meta = #"{"timestamp":"2026-11-29T00:00:00.000Z","type":"session_meta","payload":{"creator_account_id":""# + account + #"","id":"s"}}"#
        return Data(([meta] + lines).joined(separator: "\n").appending("\n").utf8)
    }

    private func codexSnapshot(used: Double, at date: Date, plan: String? = "Pro") throws -> QuotaSnapshot {
        let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used,
                                 resetsAt: date.addingTimeInterval(3 * 86_400), windowSeconds: 7 * 86_400)
        var snapshot = try QuotaSnapshot.headlined(by: [window], provider: .openai, fetchedAt: date, planLabel: nil)
        snapshot.planLabel = plan
        return snapshot
    }

    func testACodexTurnsLimitsAreReadFromItsSessionWithoutCallingOpenAI() throws {
        let sessions = try makeFolder()
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        let older = sessions.appendingPathComponent("2026/11/28", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: older, withIntermediateDirectories: true)
        let now = Date()
        let resumed = older.appendingPathComponent("rollout-a.jsonl")
        try session([tokenCount(at: now.addingTimeInterval(-3600), used: 10)]).write(to: resumed)
        try session([tokenCount(at: now.addingTimeInterval(-20), used: 41), #"{"type":"event_msg","payload":{"type":"agent_message"}}"#])
            .write(to: day.appendingPathComponent("rollout-b.jsonl"))

        let reading = try XCTUnwrap(CodexSessionReader.reading(in: sessions, account: "acct-test", now: now))
        XCTAssertEqual(reading.windows.first?.used, 41, "The newest session's last rate limits")
        XCTAssertEqual(reading.windows.first?.minutes, 10_080)
        XCTAssertNil(CodexSessionReader.reading(in: sessions, account: "acct-other", now: now), "Another account's session never stands in")
        XCTAssertNil(CodexSessionReader.reading(in: sessions, account: nil, now: now), "Nor one that can't be tied to an account")

        try session([tokenCount(at: now.addingTimeInterval(-300), used: 10), tokenCount(at: now.addingTimeInterval(-5), used: 47)]).write(to: resumed)
        XCTAssertEqual(CodexSessionReader.reading(in: sessions, changed: [resumed], account: "acct-test", now: now)?.windows.first?.used, 47,
                       "A conversation resumed from an earlier day is read from the file that changed")

        let base = try codexSnapshot(used: 30, at: now.addingTimeInterval(-300))
        let merged = try XCTUnwrap(reading.merged(into: base))
        XCTAssertEqual(merged.windows.first?.usedPercent, 41)
        XCTAssertEqual(merged.usedPercent, 41)
        XCTAssertEqual(merged.planLabel, "Pro", "What the API knows and the session doesn't stays")
        XCTAssertNil(reading.merged(into: try codexSnapshot(used: 30, at: now)), "Not older than the last check")
        XCTAssertNil(reading.merged(into: try codexSnapshot(used: 30, at: now.addingTimeInterval(-300), plan: "Plus")), "Not another account's plan")
        XCTAssertNil(reading.merged(into: nil), "Not without a check to build on")
        var both = try codexSnapshot(used: 30, at: now.addingTimeInterval(-300))
        both.windows.append(QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 12, resetsAt: now, windowSeconds: 5 * 3600))
        let partial = try XCTUnwrap(reading.merged(into: both))
        XCTAssertEqual(partial.windows.first?.usedPercent, 41, "The week the turn reported is new")
        XCTAssertEqual(partial.windows.last?.usedPercent, 12, "The session it didn't report keeps its value")
        XCTAssertEqual(partial.fetchedAt, both.fetchedAt, "and nothing looks checked more recently than the last full check")
        var review = try codexSnapshot(used: 30, at: now.addingTimeInterval(-300))
        review.windows.append(QuotaWindow(id: "code-review", kind: .weekly, title: "Code review", usedPercent: 5, resetsAt: now, windowSeconds: 7 * 86_400))
        let withReview = try XCTUnwrap(reading.merged(into: review), "An account with a code-review window still gets its turns")
        XCTAssertEqual(withReview.usedPercent, 41)
        XCTAssertEqual(withReview.fetchedAt, review.fetchedAt)
        XCTAssertNil(CodexSessionReader.parse(Data(tokenCount(at: now, used: 5, limit: "other-model").utf8), account: "a"), "Only Codex's own limit")
        XCTAssertNil(CodexSessionReader.parse(Data(tokenCount(at: now, used: 5, plan: "").utf8), account: "a"), "Not without a plan")
        XCTAssertNil(CodexSessionReader.reading(in: sessions, account: "acct-test", now: now.addingTimeInterval(CodexSessionReader.maxAge + 60)), "Not a stale session")
    }

    func testAFolderCreatedAfterLaunchIsWatchedOnceItAppears() throws {
        let parent = try makeFolder()
        let bridge = parent.appendingPathComponent("bridge", isDirectory: true)
        let seen = Mutex<Set<Provider>>([])
        let watcher = UsageActivityWatcher(routes: [.init(folder: bridge, provider: .claude)], latency: 0.02) { providers, _ in
            seen.withLock { $0.formUnion(providers) }
        }
        watcher.start()
        defer { watcher.stop() }
        XCTAssertTrue(watcher.isWatching, "The nearest folder that's there stands in for one that isn't yet")
        Thread.sleep(forTimeInterval: 0.08)
        try Data("x".utf8).write(to: parent.appendingPathComponent("unrelated.txt"))
        Thread.sleep(forTimeInterval: 0.08)
        XCTAssertTrue(seen.withLock { $0 }.isEmpty, "Only the folder it stands in for counts")
        try FileManager.default.createDirectory(at: bridge, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: bridge.appendingPathComponent("claude-rate-limits.json"))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, seen.withLock({ $0 }).isEmpty { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(seen.withLock { $0 }, [.claude])
    }

    @MainActor
    func testOneProvidersActivityDoesNotStandInForEveryonesCheck() async throws {
        let defaults = makeDefaults()
        defaults.set(["claude", "cursor"], forKey: "enabledProviders")
        let claude = ActivityCalls()
        let cursor = ActivityCalls()
        let store = QuotaStore(settings: AppSettings(defaults: defaults),
                               clients: [CountingClient(provider: .claude, calls: claude), CountingClient(provider: .cursor, calls: cursor)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.05
        store.noteActivity([.claude])
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, claude.count < 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(claude.count, 1)
        XCTAssertEqual(cursor.count, 0)
        await store.refresh()
        XCTAssertEqual(cursor.count, 1, "The timer's check right after still checks everyone")
    }

    @MainActor
    func testClaudeIsNotHeldBehindCodexsWait() async throws {
        let defaults = makeDefaults()
        defaults.set(["claude", "openai"], forKey: "enabledProviders")
        let claude = ActivityCalls()
        let codex = ActivityCalls()
        let store = QuotaStore(settings: AppSettings(defaults: defaults),
                               clients: [CountingClient(provider: .claude, calls: claude), CountingClient(provider: .openai, calls: codex)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.01
        store.activityFloor = 30
        store.codexSessions = try makeFolder()
        store.codexAccount = { nil }
        defer { store.stop() }
        store.noteActivity([.openai])
        var deadline = Date().addingTimeInterval(3)
        while Date() < deadline, codex.count < 1 { try await Task.sleep(for: .milliseconds(5)) }
        store.noteActivity([.openai])
        try await Task.sleep(for: .milliseconds(30))
        let asked = Date()
        store.noteActivity([.claude])
        deadline = Date().addingTimeInterval(3)
        while Date() < deadline, claude.count < 1 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(claude.count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 1, "Claude's turn is read while Codex waits out its 30 seconds")
        XCTAssertEqual(codex.count, 1)
    }

    @MainActor
    func testACompletedTurnIsReadAtOnceEvenWhileTheAPIIsResting() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let codex = ActivityCalls()
        let sessions = try makeFolder()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [CountingClient(provider: .openai, calls: codex)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.01
        store.activityFloor = 30
        store.codexSessions = sessions
        store.codexAccount = { "acct-test" }
        defer { store.stop() }
        await store.refresh(force: true)
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appendingPathComponent("rollout.jsonl")
        try session([#"{"type":"event_msg","payload":{"type":"agent_message"}}"#]).write(to: file)
        store.noteActivity([.openai], paths: [file.path])
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(codex.count, 1, "A write without limits waits out the API's 30 seconds")
        try session([tokenCount(at: Date().addingTimeInterval(0.05), used: 58)]).write(to: file)
        let asked = Date()
        store.noteActivity([.openai], paths: [file.path])
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 58 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.first?.usedPercent, 58)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 1, "The turn's limits are read at once, not after the wait")
        XCTAssertEqual(codex.count, 1)
    }

    @MainActor
    func testAPromptWrittenBeforeTheTurnsLimitsDoesNotCallOpenAI() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let codex = ActivityCalls()
        let sessions = try makeFolder()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [CountingClient(provider: .openai, calls: codex)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.005
        store.activityFloor = 0.2
        let clockOffset = Mutex<TimeInterval>(0)
        store.activityClock = { Date().addingTimeInterval(clockOffset.withLock { $0 }) }
        store.activitySleep = { _ in try await Task.sleep(for: .milliseconds(5)) }
        store.codexSessions = sessions
        store.codexAccount = { "acct-test" }
        defer { store.stop() }
        await store.refresh(force: true)
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appendingPathComponent("rollout.jsonl")
        var lines = [tokenCount(at: Date().addingTimeInterval(0.05), used: 50)]
        try session(lines).write(to: file)
        store.noteActivity([.openai], paths: [file.path])
        var deadline = Date().addingTimeInterval(3)
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 50 { try await Task.sleep(for: .milliseconds(5)) }
        for turn in 1...3 {
            clockOffset.withLock { $0 += 0.5 }
            lines.append(#"{"type":"response_item","payload":{"type":"message"}}"#)
            try session(lines).write(to: file)
            store.noteActivity([.openai], paths: [file.path])
            try await Task.sleep(for: .milliseconds(25))
            lines.append(tokenCount(at: Date().addingTimeInterval(0.05 + Double(turn) * 0.01), used: 50 + Double(turn)))
            try session(lines).write(to: file)
            store.noteActivity([.openai], paths: [file.path])
            deadline = Date().addingTimeInterval(3)
            while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 50 + Double(turn) { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.first?.usedPercent, 50 + Double(turn))
        }
        XCTAssertEqual(codex.count, 1, "A prompt line ahead of the turn's limits waits for them instead of calling OpenAI")
    }

    @MainActor
    func testAfterAnAccountSwitchTheSessionWaitsForACheckOfTheNewAccount() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let codex = ActivityCalls()
        let sessions = try makeFolder()
        let account = Mutex("acct-a")
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [CountingClient(provider: .openai, calls: codex)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.05
        store.activityFloor = 0.2
        store.codexSessions = sessions
        store.codexAccount = { account.withLock { $0 } }
        defer { store.stop() }
        await store.refresh(force: true)
        account.withLock { $0 = "acct-b" }
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appendingPathComponent("rollout.jsonl")
        try session([tokenCount(at: Date().addingTimeInterval(0.05), used: 77)], account: "acct-b").write(to: file)
        store.noteActivity([.openai], paths: [file.path])
        var deadline = Date().addingTimeInterval(3)
        while Date() < deadline, codex.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(codex.count, 2, "The new account's turn is never merged onto the old account's check: OpenAI is asked first")
        XCTAssertNotEqual(store.statuses[.openai]?.snapshot?.windows.first?.usedPercent, 77)
        try session([tokenCount(at: Date().addingTimeInterval(0.05), used: 79)], account: "acct-b").write(to: file)
        store.noteActivity([.openai], paths: [file.path])
        deadline = Date().addingTimeInterval(3)
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 79 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.first?.usedPercent, 79, "and once it has been checked, its turns are read locally")
        XCTAssertEqual(codex.count, 2)
    }

    @MainActor
    func testATurnThatLandsWhileTheSessionIsBeingReadIsReadNext() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let codex = ActivityCalls()
        let sessions = try makeFolder()
        let reads = Mutex(0)
        let armed = Mutex(false)
        let paused = Mutex(false)
        let readEntered = AsyncTestGate()
        let releaseRead = DispatchSemaphore(value: 0)
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [CountingClient(provider: .openai, calls: codex)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.005
        store.activitySleep = { _ in try await Task.sleep(for: .milliseconds(5)) }
        store.codexSessions = sessions
        store.codexAccount = {
            reads.withLock { $0 += 1 }
            let shouldPause = armed.withLock { isArmed -> Bool in
                guard isArmed else { return false }
                return paused.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
            }
            if shouldPause {
                readEntered.open()
                _ = releaseRead.wait(timeout: .now() + 5)
            }
            return "acct-test"
        }
        defer { store.stop(); readEntered.open(); releaseRead.signal() }
        await store.refresh(force: true)
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appendingPathComponent("rollout.jsonl")
        var lines = [tokenCount(at: Date().addingTimeInterval(0.05), used: 40)]
        try session(lines).write(to: file)
        armed.withLock { $0 = true }
        store.noteActivity([.openai], paths: [file.path])
        await readEntered.wait()
        lines.append(tokenCount(at: Date().addingTimeInterval(0.1), used: 44))
        try session(lines).write(to: file)
        store.noteActivity([.openai], paths: [file.path])
        releaseRead.signal()
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 44 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.first?.usedPercent, 44, "The turn that landed mid-read isn't lost")
        while Date() < deadline, reads.withLock({ $0 }) < 3 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThanOrEqual(reads.withLock { $0 }, 3, "A change noted during a read gets a pass of its own")
    }

    @MainActor
    func testANewSessionWithNoLimitsYetDoesNotCallOpenAI() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let codex = ActivityCalls()
        let sessions = try makeFolder()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [CountingClient(provider: .openai, calls: codex)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.005
        store.activityFloor = 0.1
        let clockOffset = Mutex<TimeInterval>(0)
        store.activityClock = { Date().addingTimeInterval(clockOffset.withLock { $0 }) }
        store.activitySleep = { _ in try await Task.sleep(for: .milliseconds(5)) }
        store.codexSessions = sessions
        store.codexAccount = { "acct-test" }
        defer { store.stop() }
        await store.refresh(force: true)
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let earlier = day.appendingPathComponent("rollout-1.jsonl")
        try session([tokenCount(at: Date().addingTimeInterval(0.05), used: 20)]).write(to: earlier)
        store.noteActivity([.openai], paths: [earlier.path])
        var deadline = Date().addingTimeInterval(3)
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 20 { try await Task.sleep(for: .milliseconds(5)) }
        clockOffset.withLock { $0 += 0.5 }
        let fresh = day.appendingPathComponent("rollout-2.jsonl")
        try session([#"{"type":"response_item","payload":{"type":"message"}}"#]).write(to: fresh)
        store.noteActivity([.openai], paths: [fresh.path])
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(codex.count, 1, "A new exec whose session has no limits yet still counts the earlier session as live")
        try session([tokenCount(at: Date().addingTimeInterval(0.1), used: 22)]).write(to: fresh)
        store.noteActivity([.openai], paths: [fresh.path])
        deadline = Date().addingTimeInterval(3)
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 22 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.first?.usedPercent, 22)
        XCTAssertEqual(codex.count, 1)
    }

    @MainActor
    func testCodexRechecksANewlyActiveSessionAfterTheActivityFloor() async throws {
        struct Client: ProviderClient {
            let provider = Provider.openai
            let calls: ActivityCalls
            let start: Date

            func fetch() async -> Result<QuotaSnapshot, ProviderError> {
                let first = calls.next() == 1
                let used = first ? 0 : 100
                let body = #"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":\#(used),"limit_window_seconds":18000},"secondary_window":{"used_percent":38,"limit_window_seconds":604800}}}"#
                do {
                    return .success(try OpenAIParser.snapshot(from: Data(body.utf8), fetchedAt: start.addingTimeInterval(first ? 0 : 30)))
                } catch {
                    return .failure(.parse)
                }
            }
        }

        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let start = Date().addingTimeInterval(-30)
        let client = Client(calls: ActivityCalls(), start: start)
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [client], cache: SnapshotCache(directory: try makeFolder()))
        let sessions = try makeFolder()
        let file = sessions.appendingPathComponent("rollout.jsonl")
        let line = tokenCount(at: start.addingTimeInterval(10), used: 41)
            .replacingOccurrences(of: #""secondary":null"#, with: #""secondary":{"used_percent":100,"window_minutes":300}"#)
        try session([line]).write(to: file)
        store.codexSessions = sessions
        store.codexAccount = { CodexSessionReader.account(in: file) }
        let delay = AsyncTestGate()
        let offset = Mutex<TimeInterval>(0)
        store.activityClock = { Date().addingTimeInterval(offset.withLock { $0 }) }
        store.activitySleep = { seconds in
            if seconds > 1 { try await delay.waitCancellable() }
        }
        defer { store.stop(); delay.open() }
        await store.refresh(force: true)
        store.noteActivity([.openai], paths: [file.path])
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, delay.enteredCount == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(delay.enteredCount, 1)
        let partial = try XCTUnwrap(store.statuses[.openai]?.snapshot)
        XCTAssertEqual(partial.usedPercent, 41)
        XCTAssertEqual(partial.windows.map(\.id), ["weekly"])
        XCTAssertEqual(partial.fetchedAt, start)
        XCTAssertEqual(client.calls.count, 1)
        offset.withLock { $0 = 31 }
        delay.open()
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.count != 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(client.calls.count, 2)
        XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.map(\.id), ["weekly", "session"])
        XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.last?.usedPercent, 100)
    }

    @MainActor
    func testCodexRecoveringFromAWaitWithTheSameUsageIsSavedAndSharedAtOnce() async throws {
        struct Client: ProviderClient {
            let provider = Provider.openai
            let calls: ActivityCalls
            let reading: QuotaSnapshot

            func fetch() async -> Result<QuotaSnapshot, ProviderError> {
                calls.next() == 1 ? .success(reading) : .failure(.rateLimited(until: Date().addingTimeInterval(1800)))
            }
        }
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let start = Date().addingTimeInterval(-ReadingFreshness.staleAfter - 600)
        let recovered = Date().addingTimeInterval(-10)
        let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 41, resetsAt: nil, windowSeconds: 7 * 86_400)
        let reading = try QuotaSnapshot.headlined(by: [window], provider: .openai, fetchedAt: start, planLabel: nil)
        let folder = try makeFolder()
        let cloud = StandInCloud()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [Client(calls: ActivityCalls(), reading: reading)],
                               cache: SnapshotCache(directory: folder), relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud))
        let clock = Mutex(Date())
        store.sharingClock = { clock.withLock { $0 } }
        let sessions = try makeFolder()
        store.codexSessions = sessions
        store.codexAccount = { "acct-test" }
        store.activitySleep = { _ in }
        defer { store.stop() }
        await store.refresh(force: true)
        clock.withLock { $0 += RelayPublishPolicy.statusInterval + 1 }
        await store.refresh(force: true)
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.state, "rateLimited")
        clock.withLock { $0 += RelayPublishPolicy.statusInterval + 1 }

        let file = sessions.appendingPathComponent("rollout.jsonl")
        let line = tokenCount(at: recovered, used: 41)
            .replacingOccurrences(of: #","resets_at":[0-9]+"#, with: "", options: .regularExpression)
        try session([line]).write(to: file)
        store.noteActivity([.openai], paths: [file.path])
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, cloud.envelopes.last?.providers.first?.state != "live" { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.state, "live")
        let saved = try XCTUnwrap(SnapshotCache(directory: folder).loadChecked()[.openai])
        XCTAssertEqual(saved.timeIntervalSince(recovered), 0, accuracy: 0.01)
    }

    @MainActor
    func testACodexTurnUpdatesTheMacFromTheSessionAndCallsOpenAIOnlyToReconcile() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let codex = ActivityCalls()
        let sessions = try makeFolder()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [CountingClient(provider: .openai, calls: codex)],
                               cache: SnapshotCache(directory: try makeFolder()))
        store.activityDelay = 0.05
        store.codexSessions = sessions
        store.codexAccount = { "acct-test" }
        defer { store.stop() }
        await store.refresh(force: true)
        XCTAssertEqual(codex.count, 1)
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try session([tokenCount(at: Date().addingTimeInterval(0.05), used: 63)]).write(to: day.appendingPathComponent("rollout.jsonl"))
        store.noteActivity([.openai])
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, store.statuses[.openai]?.snapshot?.windows.first?.usedPercent != 63 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.statuses[.openai]?.snapshot?.windows.first?.usedPercent, 63, "The turn's own numbers, at once")
        XCTAssertEqual(codex.count, 1, "with no call to OpenAI inside the reconcile spacing")
    }
}

private final class ActivityCalls: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
}

private struct CountingClient: ProviderClient {
    let provider: Provider
    let calls: ActivityCalls

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let count = calls.next()
        let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: Double(10 + count),
                                 resetsAt: Date().addingTimeInterval(86_400), windowSeconds: 7 * 86_400)
        return (try? QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: Date(), planLabel: nil)).map { .success($0) } ?? .failure(.parse)
    }
}
