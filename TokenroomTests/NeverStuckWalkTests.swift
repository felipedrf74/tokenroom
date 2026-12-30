import CloudKit
import Synchronization
import XCTest
@testable import Tokenroom

@MainActor
class NeverStuckWalk: XCTestCase {
    fileprivate func walk(_ seeds: Range<UInt64>) async throws {
        try SwiftJobs.takeOver()
        defer { SwiftJobs.handBack() }
        let started = ContinuousClock.now
        var stuck: [String: (count: Int, example: String)] = [:]
        for seed in seeds {
            SwiftJobs.shuffle(seed)
            let mac = WalkingMac(seed: seed)
            for problem in await mac.walk(events: 30) {
                stuck[problem, default: (0, "seed \(seed): \(mac.trace.joined(separator: ", "))")].count += 1
            }
        }
        print("walked \(seeds.count) sequences in \(ContinuousClock.now - started)")
        for (problem, seen) in stuck.sorted(by: { $0.key < $1.key }) {
            XCTFail("\(problem) in \(seen.count) of \(seeds.count) sequences. First, \(seen.example)")
        }
    }
}

final class NeverStuckWalkATests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(0..<125) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(125..<250) }
}

final class NeverStuckWalkBTests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(250..<375) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(375..<500) }
}

final class NeverStuckWalkCTests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(500..<625) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(625..<750) }
}

final class NeverStuckWalkDTests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(750..<875) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(875..<1000) }
}

final class NeverStuckWalkETests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(1000..<1125) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(1125..<1250) }
}

final class NeverStuckWalkFTests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(1250..<1375) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(1375..<1500) }
}

final class NeverStuckWalkGTests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(1500..<1625) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(1625..<1750) }
}

final class NeverStuckWalkHTests: NeverStuckWalk {
    func testTheMacRefreshesAndSendsAgainAfterAnySequence() async throws { try await walk(1750..<1875) }
    func testTheMacRefreshesAndSendsAgainAfterAnySequenceSecondHalf() async throws { try await walk(1875..<2000) }
}

private enum SwiftJobs {
    private typealias Enqueue = @convention(thin) (UnownedJob) -> Void
    private typealias Hook = @convention(thin) (UnownedJob, Enqueue) -> Void
    private static let waiting = Mutex((jobs: [UnownedJob](), dice: SplitMix(state: 0)))

    static func takeOver() throws {
        try hook().pointee = { job, _ in
            SwiftJobs.waiting.withLock { $0.jobs.append(job) }
            DispatchQueue.main.async {
                let next = SwiftJobs.waiting.withLock { $0.jobs.remove(at: Int($0.dice.next() % UInt64($0.jobs.count))) }
                next.runSynchronously(on: unsafeBitCast((0, 0), to: UnownedSerialExecutor.self))
            }
        }
    }

    static func handBack() { try? hook().pointee = nil }

    static func shuffle(_ seed: UInt64) { waiting.withLock { $0.dice = SplitMix(state: ~seed) } }

    static func finish() async {
        await withCheckedContinuation { done in
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
                while CFRunLoopRunInMode(.defaultMode, 0, true) == .handledSource {}
                done.resume()
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    private static func hook() throws -> UnsafeMutablePointer<Hook?> {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)
        return try XCTUnwrap(dlsym(everyImage, "swift_task_enqueueGlobal_hook")).assumingMemoryBound(to: Hook?.self)
    }
}

private enum Step: CaseIterable {
    case sleep, sleepThatNeverCame, wake, wakeNeverAnnounced, screenWakes
    case networkLost, networkBack, networkBackNeverAnnounced
    case accountChanged, signedOut, signedIn, signedInNeverAnnounced, accountUnclear, accountClear
    case storageFull, storageFreed, iCloudAsksToWait
    case providerAsksToWait, providerFails, providerRecovers
    case userRefreshes, popoverOpens, loginChanges, providerTurnedOffAndOn, intervalChanges
    case syncOff, syncOn
    case secondsPass, minutesPass, longPasses
}

@MainActor
private final class WalkingMac {
    private(set) var trace: [String] = []
    private let world = WalkWorld()
    private let time: WalkTime
    private let store: QuotaStore
    private let publisher: RelayPublisher
    private var dice: SplitMix

    init(seed: UInt64) {
        dice = SplitMix(state: seed)
        time = WalkTime(world, answersLate: seed % 2 == 1, seed: seed)
        let world = world, time = time
        let settings = AppSettings(defaults: MemoryDefaults(["enabledProviders": [Provider.cursor.rawValue, Provider.copilot.rawValue],
                                                             "knownProviders": Provider.allCases.map(\.rawValue)]))
        publisher = RelayPublisher(defaults: MemoryDefaults([:]), cloud: WalkCloud(world: world, time: time))
        let began = world.now, start = ContinuousClock.now
        publisher.uptime = { start + .seconds(world.now.timeIntervalSince(began)) }
        store = QuotaStore(settings: settings, clients: [WalkClient(provider: .cursor, world: world, time: time), WalkClient(provider: .copilot, world: world, time: time)],
                           cache: SnapshotCache(directory: URL(fileURLWithPath: "/dev/null/walk")), relay: publisher)
        for clock in [\QuotaStore.checkClock, \.retryClock, \.recoveryClock, \.sharingClock, \.demandClock, \.activityClock] { store[keyPath: clock] = { world.now } }
        store.timeAsleep = { world.look { $0.slept } }
        store.waitForNextCheck = { try await time.sleep($0) }
        store.waitBeforeSharing = { try await time.sleep($0) }
        store.waitBeforeRecovery = { try await time.sleep($0) }
        store.waitBeforeOfflineRetry = { try? await time.sleep(QuotaStore.offlineRetryDelay) }
        store.waitForDemandPoll = { try await time.sleep($0 * 10) }
        store.waitToProveAwake = { try await time.sleep($0) }
        store.waitToAge = { _ in try await time.sleep(1e9) }
    }

    func walk(events: Int) async -> [String] {
        store.startDemandWatch()
        store.startChecking()
        await SwiftJobs.finish()
        for _ in 0..<events { await take(Step.allCases[Int(dice.next() % UInt64(Step.allCases.count))]) }
        let problems = await checkItComesBack()
        store.stop()
        await SwiftJobs.finish()
        time.dropAll()
        return problems + world.look { $0.tooEarly.sorted() }
    }

    private func announceTheAccount() {
        world.change { state in
            if let account = state.account, state.cloudAskedOf[account] != account { state.cloudAskedAt[account] = nil }
            state.recognized = nil
            state.notices += 1
        }
        store.accountChanged()
    }

    private func seconds(_ range: ClosedRange<Int>) -> TimeInterval {
        TimeInterval(range.lowerBound + Int(dice.next() % UInt64(range.count)))
    }

    private func take(_ step: Step) async {
        trace.append("\(step)")
        if ![.wake, .wakeNeverAnnounced, .networkLost, .networkBack, .networkBackNeverAnnounced, .secondsPass, .minutesPass, .longPasses,
             .accountChanged, .signedOut, .signedIn, .signedInNeverAnnounced, .accountUnclear, .accountClear, .storageFull, .storageFreed,
             .providerFails, .providerRecovers].contains(step) {
            world.change { $0.isAsleep = false }
        }
        switch step {
        case .sleep:
            store.willSleep()
            await SwiftJobs.finish()
            world.change { $0.isAsleep = true }
            await pass(seconds(60...7200))
        case .sleepThatNeverCame: store.willSleep()
        case .wake:
            world.change { $0.isAsleep = false }
            store.macWoke()
        case .wakeNeverAnnounced: world.change { $0.isAsleep = false }
        case .screenWakes: store.macIsInUse()
        case .networkLost: world.change { $0.isOnline = false }
        case .networkBack:
            world.change { $0.isOnline = true }
            store.networkReturned()
        case .networkBackNeverAnnounced: world.change { $0.isOnline = true }
        case .accountChanged:
            world.change { $0.signIn() }
            announceTheAccount()
        case .signedOut:
            world.change { $0.account = nil }
            announceTheAccount()
        case .signedIn:
            world.change { if $0.account == nil { $0.signIn() } }
            announceTheAccount()
        case .signedInNeverAnnounced: world.change { if $0.account == nil { $0.signIn() } }
        case .accountUnclear:
            world.change { $0.isClear = false }
            announceTheAccount()
        case .accountClear: world.change { $0.isClear = true }
        case .storageFull: world.change { $0.isFull = true }
        case .storageFreed: world.change { $0.isFull = false }
        case .iCloudAsksToWait:
            let wait = seconds(30...1200)
            world.change { $0.cloudAsk = wait }
        case .providerAsksToWait:
            let wait = seconds(30...1200)
            world.change { $0.providerAsk = wait }
        case .providerFails: world.change { $0.providerFails = true }
        case .providerRecovers: world.change { $0.providerFails = false }
        case .userRefreshes: await ask { await self.store.refreshNow() }
        case .popoverOpens: await finish { await self.store.refreshIfStale() }
        case .loginChanges:
            world.change { $0.providerAskedUntil[.cursor] = nil }
            await ask { await self.store.credentialsChanged(for: .cursor) }
        case .providerTurnedOffAndOn:
            await finish { await self.store.setEnabled(.cursor, false)?.value }
            await ask { await self.store.setEnabled(.cursor, true)?.value }
        case .intervalChanges: store.setRefreshMinutes(store.settings.refreshMinutes == 10 ? 5 : 10)
        case .syncOff: publisher.isEnabled = false
        case .syncOn: publisher.isEnabled = true
        case .secondsPass: await pass(seconds(1...30))
        case .minutesPass: await pass(seconds(31...300))
        case .longPasses: await pass(seconds(301...1500))
        }
        await SwiftJobs.finish()
    }

    private func ask(_ request: @escaping @MainActor () async -> Void) async {
        let before = world.look { $0.attempts }
        let mayWait = world.look { state in state.providerAskedUntil[.cursor].map { $0 > state.now } ?? false }
        let asked = world.now
        await finish(request)
        let wasToldToWait = world.look { $0.providerAskedAt[.cursor].map { $0 >= asked } ?? false }
        if !mayWait, !wasToldToWait, world.look({ $0.attempts }) == before { world.change { $0.tooEarly.insert("A refresh the user asked for was dropped") } }
    }

    private func finish(_ request: @escaping @MainActor () async -> Void) async {
        var isDone = false
        Task {
            await request()
            isDone = true
        }
        await SwiftJobs.finish()
        let end = world.now.addingTimeInterval(600)
        while !isDone, time.fireNext(before: end) { await SwiftJobs.finish() }
        if !isDone { world.change { $0.tooEarly.insert("A refresh the user asked for never ended") } }
    }

    private func checkItComesBack() async -> [String] {
        let isAnnounced = dice.next() % 2 == 0
        time.answersLate = false
        trace.append(isAnnounced ? "all is well" : "all is well, never announced")
        let cameBack = world.look { !$0.isOnline }, wasAsleep = world.look { $0.isAsleep }
        world.change {
            $0.isAsleep = false
            $0.isOnline = true
            $0.isClear = true
            $0.isFull = false
            $0.providerFails = false
            $0.cloudAsk = nil
            $0.providerAsk = nil
            if $0.account == nil { $0.signIn() }
        }
        if !publisher.isEnabled { publisher.isEnabled = true }
        if isAnnounced {
            if wasAsleep { store.macWoke() }
            if cameBack { store.networkReturned() }
        }
        await SwiftJobs.finish()
        let asked = world.look { state in
            ([state.account.flatMap { state.cloudAskedUntil[$0] }] + state.providerAskedUntil.values.map { $0 }).compactMap { $0 }.max() ?? .distantPast
        }
        if asked > world.now { await pass(asked.timeIntervalSince(world.now)) }
        let back = world.now
        await pass(600)
        await SwiftJobs.finish()
        var problems: [String] = []
        world.look { state in
            if (state.lastReading ?? .distantPast) < back { problems.append("No provider was read") }
            if state.lastSend?.account != state.account || (state.lastSend?.at ?? .distantPast) < back { problems.append("Nothing was sent") }
        }
        guard case .sent = publisher.state else { return problems + ["iCloud still says \(publisher.state)".replacing(#/Date.*|[0-9]{4}-.*/#, with: "")] }
        return problems
    }

    private func pass(_ seconds: TimeInterval) async {
        guard !world.look({ $0.isAsleep }) else { return time.passAsleep(seconds) }
        let end = world.now.addingTimeInterval(seconds)
        while time.fireNext(before: end) { await SwiftJobs.finish() }
        world.change { $0.now = end }
    }
}

private final class WalkWorld: Sendable {
    struct State {
        var now = Date(timeIntervalSince1970: 4_102_444_800)
        var isAsleep = false
        var slept: TimeInterval = 0
        var isOnline = true
        var accounts = 1
        var account: Int? = 1
        var isClear = true
        var isFull = false
        var cloudAsk: TimeInterval?
        var cloudAskedAt: [Int: Date] = [:]
        var cloudAskedUntil: [Int: Date] = [:]
        var cloudAskedOf: [Int: Int] = [:]
        var recognized: Int?
        var notices = 0
        var providerAsk: TimeInterval?
        var providerAskedAt: [Provider: Date] = [:]
        var providerAskedUntil: [Provider: Date] = [:]
        var providerFails = false
        var attempts = 0
        var lastReading: Date?
        var lastSend: (account: Int, at: Date)?
        var tooEarly: Set<String> = []

        mutating func signIn() {
            accounts += 1
            account = accounts
        }
    }

    private let state = Mutex(State())

    var now: Date { look { $0.now } }
    func look<T: Sendable>(_ read: (State) -> T) -> T { state.withLock { read($0) } }
    func change<T: Sendable>(_ write: (inout State) throws -> T) rethrows -> T { try state.withLock { try write(&$0) } }
}

@MainActor
private final class WalkTime {
    private let world: WalkWorld
    private var sleepers: [Int: (due: Date, wake: CheckedContinuation<Void, any Error>)] = [:]
    private var order = 0
    private var dice: SplitMix
    var answersLate: Bool

    init(_ world: WalkWorld, answersLate: Bool, seed: UInt64) {
        self.world = world
        self.answersLate = answersLate
        dice = SplitMix(state: seed &+ 1 << 32)
    }

    func answer() async throws {
        guard answersLate, dice.next() % 2 == 0 else { return }
        try await sleep(Double(dice.next() % 15) + 0.5)
    }

    func sleep(_ seconds: TimeInterval) async throws {
        order += 1
        let id = order
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else { return wake.resume(throwing: CancellationError()) }
                sleepers[id] = (world.now.addingTimeInterval(max(0, seconds)), wake)
            }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.wake.resume(throwing: CancellationError()) }
        }
    }

    func fireNext(before end: Date) -> Bool {
        guard let next = sleepers.min(by: { ($0.value.due, $0.key) < ($1.value.due, $1.key) }), next.value.due <= end else { return false }
        world.change { $0.now = max($0.now, next.value.due) }
        sleepers.removeValue(forKey: next.key)?.wake.resume()
        return true
    }

    func passAsleep(_ seconds: TimeInterval) {
        world.change {
            $0.now += seconds
            $0.slept += seconds
        }
        for id in sleepers.keys { sleepers[id]?.due += seconds }
    }

    func dropAll() {
        for sleeper in sleepers.values { sleeper.wake.resume(throwing: CancellationError()) }
        sleepers = [:]
    }
}

private struct WalkClient: ProviderClient {
    let provider: Provider
    let world: WalkWorld
    let time: WalkTime

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let provider = provider, reach = TokenroomHTTP.reach, asked = world.now
        if provider == .cursor { world.change { $0.attempts += 1 } }
        do { try await time.answer() } catch { return .failure(.unreachable) }
        return world.change { state in
            let now = state.now
            guard state.isOnline else {
                reach?.noteOffline()
                return .failure(.unreachable)
            }
            reach?.noteAnswer()
            if let until = state.providerAskedUntil[provider], until > now {
                if let at = state.providerAskedAt[provider], at < asked { state.tooEarly.insert("A provider was asked before the wait it asked for was over") }
                return .failure(.rateLimited(until: until))
            }
            if let wait = state.providerAsk {
                state.providerAsk = nil
                state.providerAskedAt[provider] = now
                state.providerAskedUntil[provider] = now.addingTimeInterval(wait)
                return .failure(.rateLimited(until: now.addingTimeInterval(wait)))
            }
            guard !state.providerFails else { return .failure(.parse) }
            if provider == .cursor { state.lastReading = now }
            let used = Double(state.attempts % 97)
            return .success(QuotaSnapshot(provider: provider, usedPercent: used, resetsAt: nil, fetchedAt: now, primaryTitle: "Weekly",
                                          windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)]))
        }
    }
}

private struct WalkCloud: RelayCloud {
    let world: WalkWorld
    let time: WalkTime

    private func call(writes: Bool = false, then finish: @Sendable (inout WalkWorld.State) -> Void = { _ in }) async throws {
        let (asked, notices) = world.look { ($0.now, $0.notices) }
        try await time.answer()
        let failure: CKError? = world.change { state in
            let now = state.now
            guard state.isOnline else { return CKError(.networkUnavailable) }
            guard state.isClear, let account = state.account else { return CKError(.notAuthenticated) }
            if let until = state.cloudAskedUntil[account], until > now {
                if let at = state.cloudAskedAt[account], at < asked { state.tooEarly.insert("iCloud was asked before the wait it asked for was over") }
                state.cloudAskedAt[account] = notices == state.notices ? now : state.cloudAskedAt[account]
                state.cloudAskedOf[account] = state.recognized
                return CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: until.timeIntervalSince(now)])
            }
            if let wait = state.cloudAsk {
                state.cloudAsk = nil
                state.cloudAskedAt[account] = notices == state.notices ? now : state.cloudAskedAt[account]
                state.cloudAskedOf[account] = state.recognized
                state.cloudAskedUntil[account] = now.addingTimeInterval(wait)
                return CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: wait])
            }
            if writes, state.isFull { return CKError(.quotaExceeded) }
            finish(&state)
            return nil
        }
        if let failure { throw failure }
    }

    func accountStatus() async throws -> CKAccountStatus {
        try await time.answer()
        return world.look { !$0.isClear ? .couldNotDetermine : $0.account == nil ? .noAccount : .available }
    }
    func accountFingerprint() async throws -> String {
        try await time.answer()
        return try world.change { state in
            guard state.isOnline else { throw CKError(.networkUnavailable) }
            guard state.isClear, let account = state.account else { throw CKError(.notAuthenticated) }
            state.recognized = account
            return "account \(account)"
        }
    }
    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws {
        try await call(writes: true) { state in state.lastSend = state.account.map { ($0, state.now) } }
    }
    func publishHistory(sourceID: String, history: RelayHistory) async throws { try await call(writes: true) }
    func alertPreferences() async throws -> AlertPreferences? {
        try await call()
        return nil
    }
    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution {
        try await call(writes: true)
        return .init(preferences: local, needsPublish: false)
    }
    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool {
        try await call()
        return false
    }
    func saveAlert(_ alert: UsageAlert) async throws -> Bool {
        try await call(writes: true)
        return true
    }
    func pruneEvents(now: Date) async throws { try await call(writes: true) }
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws { try await call(writes: true) }
    func resetZone() async {}
    func liveDemand() async throws -> LiveDemand? {
        try await call()
        return nil
    }
}

private struct SplitMix {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any]

    init(_ values: [String: Any]) {
        self.values = values
        super.init(suiteName: "tokenroom.tests.memory")!
    }

    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    override func set(_ value: Bool, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Int, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Double, forKey key: String) { set(value as Any?, forKey: key) }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
    override func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
}
