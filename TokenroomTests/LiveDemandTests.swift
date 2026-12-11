import CloudKit
import Synchronization
import XCTest
@testable import Tokenroom

final class LiveDemandTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        suites.forEach(TestDefaults.remove)
        suites = []
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let name = "tokenroom.tests.live.\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    private func demand(_ viewers: [String: (asked: TimeInterval, until: TimeInterval)]) -> LiveDemand {
        LiveDemand(viewers: viewers.mapValues { LiveDemand.Viewer(requestedAt: at($0.asked), until: at($0.until)) })
    }

    func testTwoViewersAskingKeepBothRequestsAndDropTheLapsedOne() {
        let first = LiveDemand().requesting("a", requestedAt: at(0), until: at(150), now: at(0))
        let both = first.requesting("b", requestedAt: at(5), until: at(155), now: at(5))
        XCTAssertEqual(Set(both.viewers.keys), ["a", "b"], "A second viewer doesn't overwrite the first")
        let later = both.requesting("b", requestedAt: at(5), until: at(320), now: at(170))
        XCTAssertEqual(Set(later.viewers.keys), ["b"], "A viewer that stopped renewing is dropped")
        XCTAssertEqual(later.releasing("b", requestedAt: at(0), now: at(171)).viewers.count, 1,
                       "A release from an earlier opening leaves a newer request in place")
        XCTAssertEqual(later.releasing("b", requestedAt: at(5), now: at(171)).viewers, [:])
    }

    func testLeavingReleasesARequestWhoseDateCameBackThroughICloud() throws {
        let asked = Date(timeIntervalSinceReferenceDate: 816_000_000.123456)
        let saved = LiveDemand().requesting("phone", requestedAt: asked, until: asked.addingTimeInterval(150), now: asked)
        let read = try LiveDemand.decode(try saved.encoded())
        XCTAssertTrue(read.releasing("phone", requestedAt: asked, now: asked.addingTimeInterval(10)).viewers.isEmpty,
                      "A fractional date that came back a bit off still releases the request")
        XCTAssertEqual(read.releasing("phone", requestedAt: asked.addingTimeInterval(5), now: asked.addingTimeInterval(10)).viewers.count, 1)
    }

    @MainActor
    func testAShareBuiltBeforeAnAccountChangeSendsNoViewersUnderTheNewAccount() async {
        let cloud = DemandCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        cloud.publishFailure = CKError(.notAuthenticated)
        await publisher.publish(reading(checkedAt: now, live: RelayLive()), now: now)
        XCTAssertEqual(publisher.state, .noAccount)
        cloud.publishFailure = nil
        cloud.holdsAccount = true
        let answering = reading(checkedAt: now, live: RelayLive(served: ["phone": now], until: now.addingTimeInterval(150)))
        let sending = Task { await publisher.publish(answering, now: now) }
        while !cloud.isHolding { await Task.yield() }
        publisher.accountChanged()
        cloud.release()
        await sending.value
        XCTAssertEqual(cloud.sent.last?.envelope.live?.served, [:])
    }

    @MainActor
    func testAFailedSendDoesNotShortenALongerWaitICloudAskedFor() async {
        let cloud = DemandCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        cloud.failure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 600.0])
        _ = await publisher.liveDemand(now: now)
        cloud.failure = nil
        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 60.0])
        await publisher.publish(reading(checkedAt: now, live: nil), force: true, now: now)
        XCTAssertGreaterThanOrEqual(publisher.nextPublishDate(reading(checkedAt: now, live: nil), now: now) ?? .distantPast,
                                    now.addingTimeInterval(600))
    }

    func testADemandFromAClockFarAheadIsIgnored() {
        let skewed = demand(["a": (0, 3600)])
        XCTAssertTrue(skewed.active(at: at(0)).isEmpty, "An until an hour away can't keep a Mac live")
        XCTAssertEqual(demand(["a": (0, 150)]).active(at: at(0)).count, 1)
    }

    func testTheMacAnswersANewViewerAtOnceThenRestsProvidersBetweenLiveRounds() {
        var responder = LiveResponder()
        XCTAssertEqual(responder.observe(nil, now: at(0)), .none)
        XCTAssertEqual(responder.pollInterval(at: at(0)), LiveResponder.idlePoll)

        XCTAssertEqual(responder.observe(demand(["a": (0, 150)]), now: at(3)), .answer(floor: LiveResponder.answerFloor))
        XCTAssertEqual(responder.relayLive.served, ["a": at(0)])
        XCTAssertEqual(responder.relayLive.until, at(150))
        XCTAssertTrue(responder.relayLive.answered("a", requestedAt: at(0)))
        XCTAssertEqual(responder.pollInterval(at: at(3)), LiveResponder.livePoll)

        XCTAssertEqual(responder.observe(demand(["a": (0, 150)]), now: at(8)), .none, "The same request isn't answered twice")
        XCTAssertEqual(responder.observe(demand(["a": (0, 210)]), now: at(60)), .none, "A renewal isn't a new request")
        XCTAssertEqual(responder.observe(demand(["a": (0, 270)]), now: at(124)), .answer(floor: LiveResponder.liveFloor),
                       "While someone watches, providers are checked again on the live spacing")

        XCTAssertEqual(responder.observe(demand(["a": (0, 270), "b": (125, 275)]), now: at(126)), .answer(floor: LiveResponder.answerFloor),
                       "A second viewer is answered at once")
        XCTAssertEqual(responder.relayLive.served, ["a": at(0), "b": at(125)])

        XCTAssertEqual(responder.observe(demand(["a": (300, 450)]), now: at(301)), .answer(floor: LiveResponder.answerFloor),
                       "Pulling to refresh asks again")
        XCTAssertEqual(responder.relayLive.served, ["a": at(300)], "Viewers that left aren't kept")

        XCTAssertEqual(responder.observe(demand(["a": (300, 450)]), now: at(451)), .none)
        XCTAssertFalse(responder.isLive(at: at(451)))
        XCTAssertEqual(responder.pollInterval(at: at(451)), LiveResponder.livePoll, "Someone who just looked is likely to look again soon")
        XCTAssertEqual(responder.pollInterval(at: at(450 + LiveResponder.recentlyLive)), LiveResponder.idlePoll)
        XCTAssertEqual(responder.relayLive, RelayLive(answers: true, served: [:], until: nil), "Once nobody watches, it only says it can answer")
    }

    func testADemandThatLapsedBeforeTheMacLookedIsNotAnswered() {
        var responder = LiveResponder()
        XCTAssertEqual(responder.observe(demand(["a": (0, 150)]), now: at(400)), .none, "A Mac waking hours later doesn't act on an old request")
    }

    func testAnOlderPhoneReadsANewMacsEnvelopeAndANewPhoneReadsAnOldMacs() throws {
        let envelope = RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: start, providers: [],
                                     live: RelayLive(served: ["a": at(0)], until: at(150)))
        let data = try envelope.encoded()
        struct OlderEnvelope: Decodable { var v: Int; var producer: String; var checkedAt: Date; var providers: [RelayProvider] }
        let older = try RelayEnvelope.decoder.decode(OlderEnvelope.self, from: data)
        XCTAssertEqual(older.producer, "mac")
        XCTAssertEqual(try RelayEnvelope.decode(data).live?.served["a"], at(0))

        let oldMac = try RelayEnvelope.decode(try RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: start, providers: []).encoded())
        XCTAssertNil(oldMac.live, "A Mac without live answers says nothing, so the iPhone doesn't ask it")
        XCTAssertFalse(String(decoding: try RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: start, providers: []).encoded(), as: UTF8.self).contains("live"))
    }

    private func reading(checkedAt: Date, live: RelayLive?) -> RelayEnvelope {
        let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 40, resetsAt: Date(timeIntervalSince1970: 2_000_000_000))
        return RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: checkedAt, providers: [
            RelayProvider(id: "cursor", name: "Cursor", shortName: "Cursor", monogram: "C", tint: "#000000",
                          state: "live", checkedAt: checkedAt, fetchedAt: checkedAt, primaryWindowID: "weekly", windows: [window]),
        ], live: live)
    }

    @MainActor
    func testAnAnswerGoesOutWithinSecondsWhereTheHeartbeatWouldWaitMinutes() async {
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        let first = reading(checkedAt: now, live: RelayLive())
        await publisher.publish(first, now: now)
        XCTAssertEqual(cloud.envelopes.count, 1)
        XCTAssertNil(publisher.nextPublishDate(first, now: now.addingTimeInterval(1)), "Saying it can answer isn't news")

        let answering = reading(checkedAt: now, live: RelayLive(served: ["a": now], until: now.addingTimeInterval(150)))
        XCTAssertEqual(publisher.nextPublishDate(answering, now: now.addingTimeInterval(1)), now.addingTimeInterval(RelayPublishPolicy.liveSpacing))
        await publisher.publish(answering, now: now.addingTimeInterval(2))
        XCTAssertEqual(cloud.envelopes.count, 2, "The answer goes out two seconds after the last send, not five minutes")

        let checked = reading(checkedAt: now.addingTimeInterval(6), live: answering.live)
        XCTAssertEqual(publisher.nextPublishDate(checked, now: now.addingTimeInterval(6)), now.addingTimeInterval(6),
                       "While live, each newer check goes out as it lands")
        await publisher.publish(checked, now: now.addingTimeInterval(6))
        XCTAssertEqual(cloud.envelopes.count, 3)
        XCTAssertNil(publisher.nextPublishDate(checked, now: now.addingTimeInterval(7)), "Nothing newer, nothing sent")

        let lapsed = reading(checkedAt: now.addingTimeInterval(200), live: RelayLive(served: ["a": now], until: now.addingTimeInterval(150)))
        XCTAssertEqual(publisher.nextPublishDate(lapsed, now: now.addingTimeInterval(200)), now.addingTimeInterval(6 + RelayPublishPolicy.heartbeat),
                       "Once the view ends, the usual heartbeat applies again")
    }

    @MainActor
    func testALiveAnswerStillWaitsOutICloudsRetryAfter() async {
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 600.0])
        await publisher.publish(reading(checkedAt: now, live: RelayLive()), now: now)
        cloud.publishFailure = nil
        let answering = reading(checkedAt: now, live: RelayLive(served: ["a": now], until: now.addingTimeInterval(150)))
        let due = publisher.nextPublishDate(answering, now: now.addingTimeInterval(5))
        XCTAssertGreaterThanOrEqual(due ?? .distantPast, now.addingTimeInterval(600), "A live answer never jumps iCloud's wait")
        await publisher.publish(answering, now: now.addingTimeInterval(5))
        XCTAssertTrue(cloud.envelopes.isEmpty)
        let read = await publisher.liveDemand(now: now.addingTimeInterval(5))
        XCTAssertNil(read, "Nor does looking for viewers")
    }

    @MainActor
    func testLookingForViewersBacksOffWithTheSender() async {
        let cloud = DemandCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        cloud.demand = demand(["a": (0, 150)])
        let read = await publisher.liveDemand(now: now)
        XCTAssertEqual(read.flatMap { $0 }?.viewers.count, 1)
        cloud.failure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 120.0])
        let throttled = await publisher.liveDemand(now: now)
        XCTAssertNil(throttled)
        XCTAssertEqual(publisher.nextPublishDate(reading(checkedAt: now, live: nil), now: now).map { $0 >= now.addingTimeInterval(120) }, true,
                       "A throttled look holds the next send off too")
        publisher.isEnabled = false
        cloud.failure = nil
        let off = await publisher.liveDemand(now: now.addingTimeInterval(500))
        XCTAssertNil(off, "With iPhone sync off, nothing is read")
        XCTAssertEqual(cloud.reads, 2)
    }
}

extension LiveDemandTests {
    @MainActor
    func testASendThatLandsAfterAThrottledLookKeepsICloudsWait() async {
        let cloud = DemandCloud()
        cloud.holdsPublish = true
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        let sending = Task { await publisher.publish(reading(checkedAt: now, live: RelayLive()), now: now) }
        while cloud.sent.isEmpty, !cloud.isHolding { await Task.yield() }
        cloud.failure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 600.0])
        _ = await publisher.liveDemand(now: now)
        cloud.release()
        await sending.value
        let answering = reading(checkedAt: now, live: RelayLive(served: ["a": now], until: now.addingTimeInterval(150)))
        XCTAssertGreaterThanOrEqual(publisher.nextPublishDate(answering, now: now.addingTimeInterval(5)) ?? .distantPast,
                                    now.addingTimeInterval(600), "The send that was out doesn't erase the wait iCloud asked for meanwhile")
    }

    @MainActor
    func testALookThatMissesTheNetworkDoesNotHoldTheMacsReadingsBack() async {
        let cloud = DemandCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        cloud.failure = CKError(.networkFailure)
        let read = await publisher.liveDemand(now: now)
        XCTAssertNil(read)
        XCTAssertEqual(publisher.nextPublishDate(reading(checkedAt: now, live: nil), now: now), now,
                       "A dropped connection is a skipped look, not five minutes without sending")
        cloud.failure = nil
        let next = await publisher.liveDemand(now: now.addingTimeInterval(5))
        XCTAssertNotNil(next, "and the next look goes ahead")
    }

    @MainActor
    func testWhileLiveTheMacRenewsItsUntilEvenWithNoNewCheck() async {
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        let answering = reading(checkedAt: now, live: RelayLive(served: ["a": now], until: now.addingTimeInterval(150)))
        await publisher.publish(answering, now: now)
        let renewed = reading(checkedAt: now, live: RelayLive(served: ["a": now], until: now.addingTimeInterval(210)))
        XCTAssertNil(publisher.nextPublishDate(renewed.withUntil(now.addingTimeInterval(170)), now: now.addingTimeInterval(20)))
        XCTAssertEqual(publisher.nextPublishDate(renewed, now: now.addingTimeInterval(60)), now.addingTimeInterval(60),
                       "A viewer still watching keeps the Mac's answer current, so the iPhone doesn't take it for gone")
    }

    @MainActor
    func testAnAccountChangeForgetsWhomTheMacAnswered() async throws {
        let defaults = makeDefaults()
        defaults.set(["cursor"], forKey: "enabledProviders")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cloud = DemandCloud()
        let asked = Date()
        cloud.demand = LiveDemand(viewers: ["phone": .init(requestedAt: asked, until: asked.addingTimeInterval(150))])
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [TimedClient(provider: .cursor, used: 30, delay: 0)],
                               cache: SnapshotCache(directory: folder), relay: RelayPublisher(defaults: defaults, cloud: cloud))
        let gate = PollGate()
        store.waitForDemandPoll = { try await gate.wait($0) }
        store.startDemandWatch()
        defer { store.stop() }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, store.relayEnvelope(at: Date()).live?.served.isEmpty != false {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.relayEnvelope(at: Date()).live?.served["phone"], asked)
        store.accountChanged()
        XCTAssertEqual(store.relayEnvelope(at: Date()).live?.served, [:], "Another account's viewers never go out under this one")
    }
}

final class SteppedPoll: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var credits = 0

    func wait(_ seconds: TimeInterval) async throws {
        let go = lock.withLock { () -> Bool in
            if credits > 0 { credits -= 1; return true }
            return false
        }
        if go { return }
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if credits > 0 { credits -= 1; return true }
                waiting = continuation
                return false
            }
            if now { continuation.resume() }
        }
        try Task.checkCancellation()
    }

    func step() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if let waiting { self.waiting = nil; return waiting }
            credits += 1
            return nil
        }
        waiter?.resume()
    }
}

extension LiveDemandTests {
    @MainActor
    func testAViewerStillWatchingIsToldTheMacIsThereEvenWhenNoProviderIsDue() async throws {
        let defaults = makeDefaults()
        defaults.set(["claude"], forKey: "enabledProviders")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cloud = DemandCloud()
        let asked = Date()
        var clock = asked
        cloud.demand = LiveDemand(viewers: ["phone": .init(requestedAt: asked, until: asked.addingTimeInterval(150))])
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [TimedClient(provider: .claude, used: 30, delay: 0)],
                               cache: SnapshotCache(directory: folder), relay: RelayPublisher(defaults: defaults, cloud: cloud))
        let poll = SteppedPoll()
        let shareGate = AsyncTestGate()
        store.sharingClock = { clock }
        store.waitBeforeSharing = { _ in await shareGate.wait() }
        store.waitForDemandPoll = { try await poll.wait($0) }
        store.startDemandWatch()
        defer { store.stop(); shareGate.open() }
        poll.step()
        var deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !cloud.sent.contains(where: { $0.envelope.providers.first?.checkedAt != nil }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let before = cloud.sent.count
        cloud.demand = LiveDemand(viewers: ["phone": .init(requestedAt: asked, until: asked.addingTimeInterval(210))])
        clock = asked.addingTimeInterval(RelayPublishPolicy.liveSpacing + 1)
        poll.step()
        shareGate.open()
        deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !cloud.sent.contains(where: { $0.envelope.live?.until == asked.addingTimeInterval(210) }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(cloud.sent.dropFirst(before).contains { $0.envelope.live?.until == asked.addingTimeInterval(210) },
                      "Claude rests between checks, and the renewed answer still goes out")
    }
}

private extension RelayEnvelope {
    func withUntil(_ until: Date) -> RelayEnvelope {
        var copy = self
        copy.live?.until = until
        return copy
    }
}

extension LiveDemandTests {
    @MainActor
    func testAChangeFromCodingGoesOutInAMinuteAndAnIdleMacKeepsItsFiveMinutes() async {
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        await publisher.publish(reading(checkedAt: now, live: nil), now: now)
        var changed = reading(checkedAt: now.addingTimeInterval(10), live: nil)
        changed.providers[0].windows[0].used = 55
        XCTAssertEqual(publisher.nextPublishDate(changed, now: now.addingTimeInterval(10)), now.addingTimeInterval(300), "Without activity, five minutes")
        publisher.noteActivity(now: now.addingTimeInterval(10))
        XCTAssertEqual(publisher.nextPublishDate(changed, now: now.addingTimeInterval(10)), now.addingTimeInterval(RelayPublishPolicy.activityInterval),
                       "A change while someone codes goes out a minute after the last send")
        let unchanged = reading(checkedAt: now.addingTimeInterval(10), live: nil)
        XCTAssertEqual(publisher.nextPublishDate(unchanged, now: now.addingTimeInterval(10)), now.addingTimeInterval(RelayPublishPolicy.heartbeat),
                       "Activity alone, with the same numbers, sends nothing sooner")
        let later = now.addingTimeInterval(10 + RelayPublishPolicy.activityWindow + 1)
        XCTAssertEqual(publisher.nextPublishDate(changed, now: later), later, "After the window, the usual rule (already due here)")
    }
}

final class DemandCloud: RelayCloud, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: LiveDemand?
    private var error: CKError?
    private var count = 0

    var demand: LiveDemand? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    var failure: CKError? {
        get { lock.withLock { error } }
        set { lock.withLock { error = newValue } }
    }

    var reads: Int { lock.withLock { count } }
    private var holding = false
    private var held: CheckedContinuation<Void, Never>?
    var holdsPublish = false
    var publishFailure: CKError?
    var holdsAccount = false

    var isHolding: Bool { lock.withLock { holding } }

    func release() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            holdsPublish = false
            defer { held = nil }
            return held
        }
        waiter?.resume()
    }

    private var published: [(at: Date, envelope: RelayEnvelope)] = []
    var sent: [(at: Date, envelope: RelayEnvelope)] { lock.withLock { published } }

    func liveDemand() async throws -> LiveDemand? {
        let (demand, failure) = lock.withLock { () -> (LiveDemand?, CKError?) in
            count += 1
            return (stored, error)
        }
        if let failure { throw failure }
        return demand
    }

    func accountStatus() async throws -> CKAccountStatus {
        if lock.withLock({ holdsAccount }) {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    held = continuation
                    holding = true
                    holdsAccount = false
                }
            }
        }
        return .available
    }
    func accountFingerprint() async throws -> String { "test" }
    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws {
        if lock.withLock({ holdsPublish }) {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    held = continuation
                    holding = true
                }
            }
        }
        if let failure = lock.withLock({ publishFailure }) { throw failure }
        lock.withLock { published.append((Date(), envelope)) }
    }
    func publishHistory(sourceID: String, history: RelayHistory) async throws {}
    func alertPreferences() async throws -> AlertPreferences? { nil }
    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution {
        AlertPreferencesSync.Resolution(preferences: local, needsPublish: false)
    }
    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { false }
    func saveAlert(_ alert: UsageAlert) async throws -> Bool { true }
    func pruneEvents(now: Date) async throws {}
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws {}
    func resetZone() async {}
}

private struct TimedClient: ProviderClient {
    let provider: Provider
    let used: Double
    let delay: TimeInterval

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        try? await Task.sleep(for: .seconds(delay))
        let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used,
                                 resetsAt: Date().addingTimeInterval(86_400), windowSeconds: 7 * 86_400)
        return (try? QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: Date(), planLabel: nil)).map { .success($0) } ?? .failure(.parse)
    }
}

final class PollGate: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func wait(_ seconds: TimeInterval) async throws {
        let first = lock.withLock { () -> Bool in
            calls += 1
            return calls == 1
        }
        if first { return }
        try await Task.sleep(for: .seconds(3600))
    }
}

private struct GatedClient: ProviderClient {
    let provider: Provider
    let used: Double
    let gate: AsyncTestGate?

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        if let gate { await gate.wait() }
        let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used,
                                 resetsAt: Date().addingTimeInterval(86_400), windowSeconds: 7 * 86_400)
        return (try? QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: Date(), planLabel: nil)).map { .success($0) } ?? .failure(.parse)
    }
}

extension LiveDemandTests {
    @MainActor
    func testTheMacAnswersAtOnceAndSendsEachProviderAsItLandsNotAfterTheSlowest() async throws {
        let defaults = makeDefaults()
        defaults.set(["cursor", "openrouter"], forKey: "enabledProviders")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cloud = DemandCloud()
        let asked = Date()
        let clock = Mutex(asked)
        cloud.demand = LiveDemand(viewers: ["phone": .init(requestedAt: asked, until: asked.addingTimeInterval(150))])
        let slowGate = AsyncTestGate()
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [
                GatedClient(provider: .cursor, used: 30, gate: nil),
                GatedClient(provider: .openrouter, used: 60, gate: slowGate),
            ],
            cache: SnapshotCache(directory: folder),
            relay: RelayPublisher(defaults: defaults, cloud: cloud)
        )
        let gate = PollGate()
        store.sharingClock = { clock.withLock { $0 } }
        store.waitBeforeSharing = { delay in
            clock.withLock { $0 = $0.addingTimeInterval(delay + 0.1) }
            await Task.yield()
        }
        store.waitForDemandPoll = { try await gate.wait($0) }
        store.startDemandWatch()
        defer { store.stop(); slowGate.open() }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !cloud.sent.contains(where: { $0.envelope.providers.first { $0.id == "cursor" }?.checkedAt != nil }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let beforeSlowReleased = cloud.sent
        let answer = try XCTUnwrap(beforeSlowReleased.first { $0.envelope.live?.answered("phone", requestedAt: asked) == true })
        XCTAssertLessThan(answer.at.timeIntervalSince(asked), 1.5, "The iPhone hears back within a second or so of the Mac looking")
        let cursorFirst = try XCTUnwrap(beforeSlowReleased.first { entry in
            entry.envelope.providers.first { $0.id == "cursor" }?.checkedAt != nil
        }, "The quick provider goes out")
        XCTAssertEqual(cursorFirst.envelope.live?.checks?["cursor"], "checked")
        XCTAssertNil(cursorFirst.envelope.live?.checks?["openrouter"])
        XCTAssertNil(cursorFirst.envelope.providers.first { $0.id == "openrouter" }?.checkedAt,
                     "before the slow one has answered")

        slowGate.open()
        while Date() < deadline, !cloud.sent.contains(where: { $0.envelope.providers.allSatisfy { $0.checkedAt != nil } }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let complete = try XCTUnwrap(cloud.sent.last)
        XCTAssertTrue(complete.envelope.providers.allSatisfy { $0.checkedAt != nil }, "and the slow one follows when it lands")
        XCTAssertEqual(complete.envelope.live?.checks?["openrouter"], "checked")
        XCTAssertTrue(complete.envelope.live?.isLive(at: Date()) == true)
    }
}

extension LiveDemandTests {
    func testViewerReceiptRequiresThisRequestAndAnActualCheck() throws {
        let now = Date(timeIntervalSince1970: 1_790_337_600)
        var live = RelayLive(served: ["phone": now], until: now.addingTimeInterval(150))
        var provider = RelayProvider(id: "cursor", name: "Cursor", shortName: "Cursor", monogram: "C", tint: "#222222",
                                     state: "live", checkedAt: now, windows: [])
        func note() -> String? { live.note(for: provider, viewer: "phone", request: now, now: now) }
        XCTAssertNil(live.note(for: provider, viewer: "other", request: now, now: now))
        XCTAssertNil(live.note(for: provider, viewer: "phone", request: now.addingTimeInterval(-1), now: now))
        XCTAssertNil(live.note(for: provider, viewer: "phone", request: now, now: now.addingTimeInterval(151)))
        XCTAssertEqual(note(), "Mac answered · waiting for a new check")
        live.eligibleAt = ["cursor": now.addingTimeInterval(45)]
        XCTAssertTrue(note()?.contains("retry after") == true)
        live.eligibleAt = nil
        live.checks = ["cursor": "failed"]
        XCTAssertEqual(note(), "Mac answered · check failed")
        live.checks = ["cursor": "partial"]
        XCTAssertEqual(note(), "Mac answered · some limits updated")
        live.checks = ["cursor": "same"]
        XCTAssertEqual(note(), "Checked · unchanged")
        live.checks = ["cursor": "changed"]
        XCTAssertEqual(note(), "Usage updated")
        provider.checkedAt = now.addingTimeInterval(-4000)
        XCTAssertEqual(note(), "Mac answered · last reading retained")
        let data = try RelayEnvelope.encoder.encode(live)
        XCTAssertEqual(try RelayEnvelope.decoder.decode(RelayLive.self, from: data), live)
    }
}
