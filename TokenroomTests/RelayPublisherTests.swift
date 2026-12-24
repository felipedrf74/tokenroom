import CloudKit
import Synchronization
import XCTest
@testable import Tokenroom

final class RelayPublisherTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        suites.forEach(TestDefaults.remove)
        suites = []
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        return defaults
    }

    private func envelope() -> RelayEnvelope {
        RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: Date(), providers: [])
    }

    private func reading(used: Double = 40, checkedAt: Date, state: String = "live") -> RelayEnvelope {
        let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used,
                                 resetsAt: checkedAt.addingTimeInterval(86_400))
        return RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: checkedAt, providers: [
            RelayProvider(id: "cursor", name: "Cursor", shortName: "Cursor", monogram: "C", tint: "#000000",
                          state: state, checkedAt: checkedAt, fetchedAt: checkedAt, primaryWindowID: "weekly", windows: [window])
        ])
    }

    @MainActor
    func testDeferredDeliveryKeepsTheExistingSpacingAndStopsWhenNothingIsPending() async {
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: StandInCloud())
        let now = Date()
        let first = reading(checkedAt: now)
        await publisher.publish(first, now: now)
        XCTAssertNil(publisher.nextPublishDate(first, now: now.addingTimeInterval(600)), "An old check needs no repeated heartbeat")

        var checkedAgain = first
        checkedAgain.providers[0].checkedAt = now.addingTimeInterval(30)
        XCTAssertEqual(publisher.nextPublishDate(checkedAgain, now: now.addingTimeInterval(30)), now.addingTimeInterval(540))

        var changed = checkedAgain
        changed.providers[0].windows[0].used = 50
        XCTAssertEqual(publisher.nextPublishDate(changed, now: now.addingTimeInterval(30)), now.addingTimeInterval(300))
        changed.providers[0].windows[0].used = 85
        XCTAssertEqual(publisher.nextPublishDate(changed, now: now.addingTimeInterval(30)), now.addingTimeInterval(60))
        publisher.isEnabled = false
        XCTAssertNil(publisher.nextPublishDate(changed, now: now.addingTimeInterval(30)))
    }

    @MainActor
    func testFailedDeliveryRetriesFromTheAnswerAndHonorsServerWait() async throws {
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 600.0])
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        let payload = reading(checkedAt: now)
        await publisher.publish(payload, now: now)
        let retry = try XCTUnwrap(publisher.nextPublishDate(payload, now: now))
        XCTAssertGreaterThanOrEqual(retry.timeIntervalSince(now), 600)
        XCTAssertLessThan(retry.timeIntervalSince(now), 605)
        cloud.publishFailure = nil
        await publisher.publish(payload, now: retry.addingTimeInterval(-1))
        XCTAssertEqual(cloud.publishStarts, 1, "No send before Retry-After")
        await publisher.publish(payload, now: retry)
        XCTAssertEqual(cloud.envelopes.count, 1)
        XCTAssertNil(publisher.nextPublishDate(payload, now: retry))
    }

    @MainActor
    func testAWaitICloudAsksForIsCountedFromItsAnswerWhateverWasAsked() async throws {
        let series = [RelayHistory.key(provider: "cursor", window: "weekly"): UsageHistory(endingAt: Date())]
        let alert = UsageAlert(id: "evt", provider: "cursor", kind: .threshold, level: 80, title: "", body: "", isUrgent: false)
        let requests: [(name: String, ask: @MainActor (RelayPublisher, Date) async -> Void)] = [
            ("readings", { await $0.publish(self.reading(checkedAt: $1), now: $1) }),
            ("history", { await $0.publishHistory(RelayHistory(series: series), now: $1) }),
            ("alert choices", { _ = await $0.syncAlertPreferences(local: AlertPreferences(), now: $1) }),
            ("an alert", { _ = await $0.sendAlerts([alert], now: $1) }),
            ("pruning", { await $0.pruneEventsIfDue(now: $1) }),
            ("a test alert", { await $0.sendTestAlert(now: $1) }),
            ("live demand", { _ = await $0.liveDemand(now: $1) }),
        ]
        for request in requests {
            let cloud = SlowRefusingCloud()
            let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
            await request.ask(publisher, Date())
            let answered = try XCTUnwrap(cloud.answeredAt, request.name)
            XCTAssertFalse(publisher.canSend(now: answered.addingTimeInterval(SlowRefusingCloud.wait - 0.02)), "\(request.name): asked again before the wait was over")
            XCTAssertTrue(publisher.canSend(now: Date().addingTimeInterval(SlowRefusingCloud.wait)), "\(request.name): held after the wait was over")
        }
    }

    @MainActor
    func testLongCloudWaitAndPermanentFailureDoNotCreateARetryLoop() async throws {
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 7200.0])
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        let payload = reading(checkedAt: now)
        await publisher.publish(payload, now: now)
        let retry = try XCTUnwrap(publisher.nextPublishDate(payload, now: now))
        XCTAssertGreaterThanOrEqual(retry.timeIntervalSince(now), 7200)
        await publisher.publish(payload, now: now.addingTimeInterval(60))
        XCTAssertEqual(cloud.publishStarts, 1)
        cloud.publishFailure = CKError(.invalidArguments)
        await publisher.publish(payload, now: retry)
        XCTAssertEqual(cloud.publishStarts, 2)
        XCTAssertNil(publisher.nextPublishDate(payload, now: retry), "A permanent failure has no automatic tight retry")
    }

    @MainActor
    func testCloudRetryRecoversWhenTheClockMovesBack() async throws {
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkFailure)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        let payload = reading(checkedAt: now)
        await publisher.publish(payload, now: now)
        cloud.publishFailure = nil
        await publisher.publish(payload, now: now.addingTimeInterval(-3600))
        XCTAssertEqual(cloud.envelopes.count, 1)
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testAniCloudCallThatNeverAnswersGivesWay() async {
        let cloud = StandInCloud(holdsPublishes: 1)
        defer { cloud.release() }
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud, iCloudBudget: 0.2)
        let started = Date()
        await publisher.publish(envelope())
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        guard case .failed("Couldn't reach iCloud. Trying again soon.", .at(let retry)) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertEqual(retry.timeIntervalSince(started), RelayPublisher.connectionRetry, accuracy: 2)
        XCTAssertNil(publisher.lastSent)

        let preferences = AlertPreferences()
        let kept = await publisher.syncAlertPreferences(local: preferences)
        XCTAssertEqual(kept, preferences)
        XCTAssertEqual(cloud.preferenceReads, 0, "Waits out the call that didn't answer")
    }

    @MainActor
    func testTurningSyncOffDuringASendKeepsItOff() async {
        let cloud = StandInCloud(holdsPublishes: 1)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud, iCloudBudget: 5)
        let sending = Task { await publisher.publish(envelope()) }
        await waitUntil { cloud.publishStarts == 1 }
        publisher.isEnabled = false
        XCTAssertEqual(publisher.state, .off)
        cloud.release()
        await sending.value
        XCTAssertEqual(cloud.envelopes.count, 1, "The send that was out still went")
        XCTAssertEqual(publisher.state, .off)

        publisher.isEnabled = true
        XCTAssertEqual(publisher.state, .waiting)
        await waitUntil { cloud.zoneResets == 1 }
        XCTAssertEqual(cloud.zoneResets, 1)
        await publisher.publish(envelope())
        XCTAssertEqual(cloud.envelopes.count, 2, "Sent again at once: what was sent before is forgotten")
    }

    @MainActor
    func testAProviderChangeDuringASendKeepsTheNextRoundDue() async {
        let cloud = StandInCloud(holdsPublishes: 1)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud, iCloudBudget: 5)
        let now = Date()
        let sending = Task { await publisher.publish(envelope(), now: now) }
        await waitUntil { cloud.publishStarts == 1 }
        publisher.providersChanged()
        cloud.release()
        await sending.value
        XCTAssertEqual(cloud.envelopes.count, 1)

        await publisher.publish(envelope(), now: now.addingTimeInterval(1))
        XCTAssertEqual(cloud.envelopes.count, 2, "The change made while the first send was out goes now")
        await publisher.publish(envelope(), now: now.addingTimeInterval(2))
        XCTAssertEqual(cloud.envelopes.count, 2, "Then nothing changed")
    }

    @MainActor
    func testABlankNameOnIPhoneIsSentAsMac() async {
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud, iCloudBudget: 5)
        publisher.label = "  "
        await publisher.publish(envelope())
        await publisher.sendTestAlert()
        publisher.label = " Studio "
        await publisher.publish(envelope())
        XCTAssertEqual(cloud.labels, ["Mac", "Studio"])
        XCTAssertEqual(cloud.eventBodies, ["Test alert from Mac. Usage alerts will look like this."])
    }

    @MainActor
    func testTurningSyncOffStopsTheAlertsNotYetSent() async {
        let cloud = StandInCloud(holdsAlerts: 1)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud, iCloudBudget: 5)
        let alerts = ["a1", "a2", "a3"].map {
            UsageAlert(id: $0, provider: "claude", kind: .threshold, level: 80, title: "", body: "", isUrgent: false)
        }
        let sending = Task { await publisher.sendAlerts(alerts) }
        await waitUntil { cloud.alertStarts == 1 }
        publisher.isEnabled = false
        cloud.release()
        let sent = await sending.value
        XCTAssertEqual(cloud.savedAlerts, ["a1"])
        XCTAssertEqual(sent.saved, ["a1"], "a2 and a3 wait in the ledger for sync to come back")
        XCTAssertEqual(publisher.state, .off)
    }
}

final class StandInCloud: RelayCloud, @unchecked Sendable {
    private let lock = NSLock()
    private var held: Int
    private var heldAlerts: Int
    private var isReleased = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var sent: [RelayEnvelope] = []
    private var sentLabels: [String] = []
    private var events: [String] = []
    private var alerts: [String] = []
    private var starts = 0
    private var alertCalls = 0
    private var resets = 0
    private var reads = 0
    private var failure: CKError?

    var publishFailure: CKError? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    init(holdsPublishes: Int = 0, holdsAlerts: Int = 0) {
        held = holdsPublishes
        heldAlerts = holdsAlerts
    }

    var envelopes: [RelayEnvelope] { lock.withLock { sent } }
    var labels: [String] { lock.withLock { sentLabels } }
    var eventBodies: [String] { lock.withLock { events } }
    var publishStarts: Int { lock.withLock { starts } }
    var savedAlerts: [String] { lock.withLock { alerts } }
    var alertStarts: Int { lock.withLock { alertCalls } }
    var zoneResets: Int { lock.withLock { resets } }
    var preferenceReads: Int { lock.withLock { reads } }

    private func waitForRelease() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if isReleased { return true }
                waiting.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func release() {
        let resumed = lock.withLock {
            isReleased = true
            let resumed = waiting
            waiting = []
            return resumed
        }
        resumed.forEach { $0.resume() }
    }

    func accountStatus() async throws -> CKAccountStatus { .available }
    func accountFingerprint() async throws -> String { "test" }

    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws {
        let holds = lock.withLock {
            starts += 1
            guard held > 0 else { return false }
            held -= 1
            return true
        }
        if holds {
            await waitForRelease()
        }
        if let failure = publishFailure { throw failure }
        lock.withLock {
            sent.append(envelope)
            sentLabels.append(label)
        }
    }

    func publishHistory(sourceID: String, history: RelayHistory) async throws {}

    func alertPreferences() async throws -> AlertPreferences? {
        lock.withLock { reads += 1 }
        return nil
    }

    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution {
        AlertPreferencesSync.Resolution(preferences: local, needsPublish: false)
    }

    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { false }
    func saveAlert(_ alert: UsageAlert) async throws -> Bool {
        let holds = lock.withLock {
            alertCalls += 1
            guard heldAlerts > 0 else { return false }
            heldAlerts -= 1
            return true
        }
        if holds {
            await waitForRelease()
        }
        lock.withLock { alerts.append(alert.id) }
        return true
    }
    func pruneEvents(now: Date) async throws {}
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws {
        lock.withLock { events.append(body) }
    }

    func resetZone() async {
        lock.withLock { resets += 1 }
    }
}

private final class SlowRefusingCloud: RelayCloud {
    static let wait: TimeInterval = 100
    private let answers = Mutex<Date?>(nil)
    var answeredAt: Date? { answers.withLock { $0 } }

    private func refuse() async throws -> Never {
        try await Task.sleep(for: .milliseconds(60))
        answers.withLock { $0 = Date() }
        throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: Self.wait])
    }

    func accountStatus() async throws -> CKAccountStatus { .available }
    func accountFingerprint() async throws -> String { "account" }
    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws { try await refuse() }
    func publishHistory(sourceID: String, history: RelayHistory) async throws { try await refuse() }
    func alertPreferences() async throws -> AlertPreferences? { try await refuse() }
    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution { try await refuse() }
    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { try await refuse() }
    func saveAlert(_ alert: UsageAlert) async throws -> Bool { try await refuse() }
    func pruneEvents(now: Date) async throws { try await refuse() }
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws { try await refuse() }
    func resetZone() async {}
    func liveDemand() async throws -> LiveDemand? { try await refuse() }
}
