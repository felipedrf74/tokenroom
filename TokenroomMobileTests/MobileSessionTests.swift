import Security
import Synchronization
import UIKit
import XCTest
@testable import TokenroomMobile

@MainActor
final class MobileSessionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach { UserDefaults(suiteName: $0)?.removePersistentDomain(forName: $0) }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        suites = []
        folders = []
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

    private func makeStore(defaults: UserDefaults, folder: URL, keychain: MemoryKeychain, vendor: Vendor,
                           keys: APIKeyStore = MobileFixtureKeychain().keys) -> MobileStore {
        MobileStore(
            defaults: defaults,
            containerIdentifier: nil,
            keys: keys,
            directory: folder, connectOnIPhone: true,
            notificationScheduler: { _ in },
            platformEffects: .inert, launchDefaults: defaults,
            sessions: keychain.store,
            sessionSend: { provider in { request in await vendor.respond(provider, request) } },
            sessionRenew: { _, _ in
                XCTFail("Sessions here don't need renewing")
                return .notDispatched
            }
        )
    }

    private func cursorSession(expiresIn: TimeInterval = 30 * 86_400) -> PhoneSession {
        PhoneSession(accessToken: "cursor-access", refreshToken: "cursor-refresh", expiresAt: now.addingTimeInterval(expiresIn),
                     tokenURL: PhoneSignIn.Cursor.tokenURL, clientID: PhoneSignIn.Cursor.clientID)
    }

    private func acceptingKeys() -> APIKeyStore {
        APIKeyStore(servicePrefix: "app.tokenroom.tests.mobile-session.keys.", keychain: .init(
            copy: { _ in (errSecItemNotFound, nil) }, add: { _ in errSecSuccess },
            update: { _, _ in errSecItemNotFound }, delete: { _ in errSecSuccess }))
    }

    func testBackgroundCheckCommitsTheFirstPlanWhileCloudKeysAndAnotherPlanWait() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        let clock = Date.now
        try keychain.store.save(cursorSession(expiresIn: clock.timeIntervalSince(now) + 3600), for: .cursor, now: clock)
        let vendor = Vendor(now: clock)
        let cloud = Gate(), sibling = Gate()
        let release = DispatchSemaphore(value: 0)
        let blocked = Mutex(false)
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.slow-keys.", keychain: .init(
            copy: { _ in
                let first = blocked.withLock { value in let first = !value; value = true; return first }
                if first { _ = release.wait(timeout: .now() + 10) }
                return (errSecItemNotFound, nil)
            }, add: { _ in errSecInteractionNotAllowed }, update: { _, _ in errSecInteractionNotAllowed },
            delete: { _ in errSecItemNotFound }
        ))
        let shown = expectation(description: "Cursor reached the other surfaces")
        shown.assertForOverFulfill = false
        var effects = MobilePlatformEffects.inert
        var scheduled = false
        effects.scheduleBackgroundRefresh = { _ in scheduled = true }
        effects.updateLiveActivities = { providers, _, _, _ in
            if providers.contains(where: { $0.id == "cursor" && $0.isLive }) { shown.fulfill() }
        }
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keys, directory: folder,
            connectOnIPhone: true, notificationScheduler: { _ in }, platformEffects: effects, launchDefaults: defaults,
            sessions: keychain.store, sessionSend: { provider in { request in
                if provider == .grokBot { await sibling.wait() }
                return vendor.answer(provider, request)
            } }, relayReads: .init(accountStatus: { await cloud.wait(); return .noAccount }, contents: { throw CancellationError() }))
        let refresh = Task { await store.backgroundRefresh() }
        await fulfillment(of: [shown], timeout: 4)
        XCTAssertTrue(scheduled)
        XCTAssertTrue(store.isRefreshing)
        XCTAssertEqual(store.reading(id: "cursor")?.origin, .thisPhone)
        let saved = PhoneCacheAccess.load(at: folder.appendingPathComponent(ReadingCache.fileName), defaults: defaults)
        XCTAssertEqual(saved?.items.map(\.id), ["cursor"])
        XCTAssertNil(saved?.cloudReadAt)
        refresh.cancel()
        release.signal()
        await cloud.open()
        await sibling.open()
        await refresh.value

        let next = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        XCTAssertEqual(next.reading(id: "cursor")?.origin, .thisPhone)
        await next.refresh(force: true)
        XCTAssertEqual(vendor.calls(.cursor), 1)
    }

    func testAPullToRefreshReadsAPlanTheMacCoversAndTheNextPassPausesAgain() async throws {
        let defaults = makeDefaults()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now)
        let covered = RelayProvider(id: "cursor", name: "Cursor", shortName: "Cursor", monogram: "C", tint: "#000000", state: "live",
                                    checkedAt: now, fetchedAt: now, primaryWindowID: "cycle",
                                    windows: [RelayWindow(id: "cycle", kind: "billingCycle", title: "This cycle", used: 42, resetsAt: now.addingTimeInterval(10 * 86_400))])
        let mac = CloudRelay.Contents(sources: [.init(id: "mac-fixture", kind: "mac", label: "Mac", modifiedAt: now,
                                                      envelope: RelayEnvelope(producer: "mac", appVersion: "1", checkedAt: now, providers: [covered]), needsNewerApp: false)],
                                      histories: [:])
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: try makeFolder(), connectOnIPhone: true, notificationScheduler: { _ in },
            platformEffects: .inert, launchDefaults: defaults, sessions: keychain.store,
            sessionSend: { provider in { request in vendor.answer(provider, request) } },
            relayReads: .init(accountStatus: { .available }, contents: { mac }))
        func saved() -> [String]? { defaults.stringArray(forKey: MacCoveragePause.defaultsKey) }

        await store.refresh(force: true, includeKeys: false, now: now)
        XCTAssertFalse(store.coverage.isEmpty)
        await store.refresh(force: true, now: now.addingTimeInterval(60))
        XCTAssertEqual(vendor.calls(.cursor), 0, "The Mac reads it")
        XCTAssertEqual(vendor.calls(.grokBot), 1, "The Mac doesn't read this one")
        XCTAssertEqual(store.pausedSessions, [.cursor])
        XCTAssertEqual(saved(), ["cursor"])

        await store.refresh(force: true, manual: true, now: now.addingTimeInterval(120))
        XCTAssertEqual(vendor.calls(.cursor), 1, "Pulling to refresh reads anyway")
        XCTAssertEqual(store.pausedSessions, [])
        XCTAssertEqual(saved(), ["cursor"], "The pause is kept for the next pass")

        await store.refresh(force: true, now: now.addingTimeInterval(14 * 60))
        XCTAssertEqual(vendor.calls(.cursor), 1, "The next pass pauses again")
        XCTAssertEqual(store.pausedSessions, [.cursor])
    }

    func testReplacingCursorRejectsBothOldResponsesAndTheOldEntitlement() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let old = Vendor(now: now, grokBotOnPlan: false, held: true)
        let replacement = Vendor(now: now.addingTimeInterval(30), held: true)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: true, notificationScheduler: { _ in },
            platformEffects: .inert, launchDefaults: defaults, sessions: keychain.store,
            sessionSend: { provider in { request in
                let vendor = old.calls(provider) == 0 ? old : replacement
                return await vendor.respond(provider, request)
            } })
        let first = Task { await store.refresh(force: true, now: now) }
        for _ in 0..<200 where old.calls(.cursor) == 0 || old.calls(.grokBot) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(old.calls(.cursor), 1)
        XCTAssertEqual(old.calls(.grokBot), 1)
        try await store.saveSession(cursorSession(), for: .cursor, now: replacement.now)
        await old.release()
        await first.value
        XCTAssertNil(store.reading(id: "cursor"))
        XCTAssertNil(store.localCheckedAt[.cursor])
        XCTAssertTrue(store.sessionProviders.contains(.grokBot))
        await replacement.release()
        for _ in 0..<200 where store.isRefreshing || replacement.calls(.cursor) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.reading(id: "cursor")?.provider.checkedAt, replacement.now)
        XCTAssertEqual(store.reading(id: "grokBot")?.provider.checkedAt, replacement.now)
    }

    func testCredentialChangeWhileClaimingDoesNotScheduleOldAlert() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let claimed = expectation(description: "Waiting for a claim")
        let gate = Gate()
        let sent = RunCount()
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: true, notificationScheduler: { _ in sent.add() },
            claimAlert: { _, _ in claimed.fulfill(); await gate.wait(); return .ours },
            platformEffects: .inert, launchDefaults: defaults, sessions: keychain.store)
        let alert = UsageAlert(id: "evt-grokBot-cycle-80-example", provider: "grokBot", kind: .threshold, level: 80,
                               title: "Usage", body: "80%", resetsAt: nil, isUrgent: false)
        let delivery = Task { await store.deliverAlerts([alert], now: now) }
        await fulfillment(of: [claimed], timeout: 3)
        try await store.removeSession(for: .cursor, now: now)
        await gate.open()
        let delivered = await delivery.value
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(sent.value, 0)
    }

    func testShortcutConfirmsOnlyNewDurableLocalChecksAndLeavesForegroundDue() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now)
        let cloud = RunCount()
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: true, notificationScheduler: { _ in },
            platformEffects: .inert, launchDefaults: defaults, sessions: keychain.store,
            sessionSend: { provider in { request in vendor.answer(provider, request) } },
            relayReads: .init(accountStatus: { cloud.add(); return .noAccount }, contents: { throw CancellationError() }))
        let first = await store.refreshFromShortcut(now: now)
        XCTAssertEqual(first, .updated)
        XCTAssertNil(store.lastRefresh)
        XCTAssertEqual(cloud.value, 0)
        let saved = try XCTUnwrap(PhoneCacheAccess.load(at: folder.appendingPathComponent(ReadingCache.fileName), defaults: defaults))
        XCTAssertEqual(Set(saved.items.map(\.id)), ["cursor", "grokBot"])
        XCTAssertNil(saved.cloudReadAt)
        let second = await store.refreshFromShortcut(now: now.addingTimeInterval(5))
        XCTAssertEqual(second, .unchanged)
        XCTAssertEqual(vendor.calls(.cursor), 1)
        XCTAssertEqual(vendor.calls(.grokBot), 1)
        await store.refresh(now: now.addingTimeInterval(6))
        XCTAssertEqual(cloud.value, 1)
        XCTAssertEqual(vendor.calls(.cursor), 1)
        store.sampleMode = true
        let sample = await store.refreshFromShortcut(now: now.addingTimeInterval(600))
        XCTAssertEqual(sample, .unavailable)
        XCTAssertEqual(vendor.calls(.cursor), 1)
    }

    func testDeferredGrokBotRecheckPreservesItsPriorExclusionUntilActualSuccess() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now)
        let excluded = now.addingTimeInterval(-2 * PhoneSignIn.notOnPlanRecheck)
        defaults.set(["grokBot": excluded], forKey: MobileStore.Keys.sessionNotOnPlan)
        let attempts = RunCount()
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: true, notificationScheduler: { _ in },
            platformEffects: .inert, launchDefaults: defaults, sessions: keychain.store,
            sessionSend: { provider in { request in
                if provider == .grokBot {
                    attempts.add()
                    if attempts.value == 1 { return .failure(.expired(PhoneSessionClient.needsSignIn)) }
                }
                return vendor.answer(provider, request)
            } }, sessionRenew: { _, _ in XCTFail("No exchange near the deadline"); return .notDispatched })
        _ = await store.refreshFromShortcut(now: now, budget: 5)
        XCTAssertEqual(attempts.value, 1)
        XCTAssertFalse(store.sessionProviders.contains(.grokBot))
        XCTAssertFalse(store.xConnections.contains(.grokBot))
        XCTAssertEqual(defaults.dictionary(forKey: MobileStore.Keys.sessionNotOnPlan)?["grokBot"] as? Date, excluded)
        await store.refresh(now: now.addingTimeInterval(1))
        XCTAssertEqual(attempts.value, 2)
        XCTAssertTrue(store.sessionProviders.contains(.grokBot))
        XCTAssertNotNil(store.reading(id: "grokBot"))
    }

    func testShortcutDoesNotQueueBehindAnotherPassOrReportSuccessOnTimeout() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now, held: true)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        let first = Task { await store.refreshFromShortcut(now: now, budget: 0.8) }
        for _ in 0..<200 where vendor.calls(.cursor) == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let busy = await store.refreshFromShortcut(now: now.addingTimeInterval(3600))
        XCTAssertEqual(busy, .busy)
        let result = await first.value
        XCTAssertEqual(result, .timedOut)
        await vendor.release()
        for _ in 0..<200 where store.isRefreshing { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(store.isRefreshing)
        XCTAssertNil(store.lastRefresh)
        XCTAssertEqual(vendor.calls(.cursor), 1)
        XCTAssertEqual(vendor.calls(.grokBot), 1)
    }

    func testColdPhoneKeepsItsOwnRevisedReadingsAcrossICloudSignOutAndBackoff() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        let now = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        try keychain.store.save(cursorSession(expiresIn: now.timeIntervalSince(self.now) + 3600), for: .cursor, now: now)
        let cache = folder.appendingPathComponent(ReadingCache.fileName)
        let pair: Set<Provider> = [.cursor, .grokBot]
        _ = try PhoneCredentials().begin(pair, at: cache).finish(pair, at: cache)
        let vendor = Vendor(now: now, cursorRetryAfter: 3600)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        let initial = await store.refreshFromShortcut(now: now)
        XCTAssertEqual(initial, .updated)
        let cold = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        cold.accountChanged()
        let check = await cold.refreshFromShortcut(now: now.addingTimeInterval(60))
        XCTAssertEqual(check, .unchanged)
        XCTAssertEqual(vendor.calls(.cursor), 1)
        XCTAssertEqual(vendor.calls(.grokBot), 1)
        XCTAssertEqual(cold.reading(id: "grokBot")?.provider.checkedAt, now)
        XCTAssertEqual(PhoneCacheAccess.load(at: cache, defaults: defaults)?.items.map(\.id), ["grokBot"])
        cold.sampleMode = true
        XCTAssertEqual(PhoneCacheAccess.load(at: cache, defaults: defaults)?.isSample, true)
    }

    func testACursorSignInReadsCursorAndGrokBotOnThisIPhone() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)

        await store.refresh(force: true, now: now)

        XCTAssertEqual(store.sessionProviders, [.cursor, .grokBot])
        XCTAssertEqual(Set(store.readings.filter { $0.origin == .thisPhone }.map(\.id)), ["cursor", "grokBot"])
        XCTAssertEqual(vendor.calls(.cursor), 1)
        XCTAssertEqual(vendor.calls(.grokBot), 1)
        XCTAssertEqual(vendor.authorizations, ["Bearer cursor-access"], "Both read with Cursor's one session")
        XCTAssertEqual(Set(vendor.urls), [PhoneSignIn.Cursor.usageURL, PhoneSignIn.Cursor.grokBotUsageURL])
        XCTAssertEqual(defaults.stringArray(forKey: MobileStore.Keys.sessionProviders), ["cursor", "grokBot"], "Widgets keep these readings")
        let saved = try XCTUnwrap(ReadingCache.load(from: folder.appendingPathComponent(ReadingCache.fileName)))
        XCTAssertTrue(saved.items.contains { $0.provider.id == "grokBot" })
        XCTAssertFalse(try XCTUnwrap(store.reading(id: "cursor")).history.isEmpty, "In the history on the pass's clock, not pruned as a week old")

        await store.refresh(force: true, now: now.addingTimeInterval(120))
        XCTAssertEqual(vendor.calls(.cursor), 1)
    }

    func testGrokBotNotOnTheCursorPlanStaysOutQuietlyUntilTheNextSignIn() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now, grokBotOnPlan: false)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)

        await store.refresh(force: true, now: now)
        XCTAssertEqual(store.sessionProviders, [.cursor])
        XCTAssertNil(store.reading(id: "grokBot"), "Neither shown nor listed as not connected")

        await store.refresh(force: true, now: now.addingTimeInterval(3 * 3600))
        XCTAssertEqual(vendor.calls(.grokBot), 1)
        XCTAssertEqual(store.sessionProviders, [.cursor])

        try await store.saveSession(cursorSession(), for: .grokBot, now: now.addingTimeInterval(3 * 3600 + 60))
        XCTAssertEqual(store.sessionProviders, [.cursor, .grokBot])
        for _ in 0..<200 where vendor.calls(.grokBot) < 2 || store.isRefreshing {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(vendor.calls(.grokBot), 2)
        XCTAssertEqual(store.sessionProviders, [.cursor], "Still not on the plan: out quietly again")
    }

    func testSigningOutRemovesBothPlans() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        await store.refresh(force: true, now: now)

        try await store.removeSession(for: .grokBot)

        XCTAssertTrue(store.sessionProviders.isEmpty)
        XCTAssertNil(keychain.store.metadata(for: .cursor), "One sign-out ends Cursor's and Grok Bot's together")
        XCTAssertNil(store.reading(id: "cursor"))
        XCTAssertNil(store.reading(id: "grokBot"))
    }

    func testSigningOutOfOnePlanReadsTheOthersOnTheSignOutsClock() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let codex = PhoneSession(accessToken: "codex-access", refreshToken: "codex-refresh", expiresAt: now.addingTimeInterval(30 * 86_400),
                                 tokenURL: PhoneSignIn.Codex.tokenURL, clientID: PhoneSignIn.Codex.clientID)
        try keychain.store.save(codex, for: .openai, now: now)
        let vendor = Vendor(now: now)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        await store.refresh(force: true, now: now)
        XCTAssertEqual(store.sessionProviders, [.openai, .cursor, .grokBot])

        try await store.removeSession(for: .openai, now: now.addingTimeInterval(600))

        XCTAssertEqual(store.sessionProviders, [.cursor, .grokBot])
        XCTAssertNil(keychain.store.metadata(for: .openai))
        XCTAssertNil(store.reading(id: "openai"))
        XCTAssertEqual(vendor.calls(.cursor), 2, "Read again by the sign-out's refresh")
    }

    func testARefreshAskedForDuringAnotherRunsOnItsOwnClock() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now, held: true)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        let start = now, later = now.addingTimeInterval(600)
        let first = Task { await store.refresh(force: true, now: start) }
        for _ in 0..<200 where vendor.calls(.cursor) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }

        let second = Task { await store.refresh(force: true, now: later) }
        for _ in 0..<10 {
            await Task.yield()
        }
        await vendor.release()
        await first.value
        await second.value

        XCTAssertEqual(vendor.calls(.cursor), 2, "Read again by the queued pass")
        XCTAssertFalse(store.isRefreshing)
    }

    func testSavingOrRemovingAKeyReadsPlansOnItsClock() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor, keys: acceptingKeys())
        await store.refresh(force: true, now: now)
        XCTAssertEqual(vendor.calls(.cursor), 1)

        try await store.saveKey("fixture-key", for: .openrouter, region: nil, now: now.addingTimeInterval(600))
        XCTAssertEqual(vendor.calls(.cursor), 2, "Read again by the saved key's refresh")
        try await store.removeKey(for: .openrouter, now: now.addingTimeInterval(1200))
        XCTAssertEqual(vendor.calls(.cursor), 3, "And by the removed key's")
    }

    func testAKeychainThatCantBeReadNowIsntASignOut() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        await store.refresh(force: true, now: now)

        keychain.locked = true
        await store.refresh(force: true, now: now.addingTimeInterval(600))

        XCTAssertEqual(store.sessionProviders, [.cursor, .grokBot], "Still listed, and still in the widgets' list")
        XCTAssertNotNil(store.reading(id: "cursor"))
        XCTAssertEqual(vendor.calls(.cursor), 1, "Not read while its session can't be")
    }

    func testAPlansRateLimitOutlastsARelaunch() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        let vendor = Vendor(now: now, cursorRetryAfter: 2 * 3600)
        let first = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        await first.refresh(force: true, now: now)
        XCTAssertEqual(vendor.calls(.cursor), 1)

        let relaunched = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        await relaunched.refresh(force: true, now: now.addingTimeInterval(600))
        XCTAssertEqual(vendor.calls(.cursor), 1)
    }

    func testAClaudeSessionAnEarlierVersionKeptIsNeverReadOrRenewed() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        try keychain.store.save(PhoneSession(accessToken: "claude-access", refreshToken: "claude-refresh", expiresAt: now.addingTimeInterval(60),
                                             tokenURL: URL(string: "https://example.invalid/token")!, clientID: "retired-client"), for: .claude, now: now)
        defaults.set(["claude", "cursor", "grokBot"], forKey: MobileStore.Keys.sessionProviders)
        let vendor = Vendor(now: now)
        let store = makeStore(defaults: defaults, folder: folder, keychain: keychain, vendor: vendor)
        XCTAssertEqual(store.sessionProviders, [.cursor, .grokBot], "Not this iPhone's from the first pass")
        XCTAssertEqual(defaults.stringArray(forKey: MobileStore.Keys.sessionProviders), ["cursor", "grokBot"], "Nor the widgets'")

        await store.refresh(force: true, now: now)

        XCTAssertEqual(vendor.calls(.claude), 0)
        XCTAssertFalse(vendor.authorizations.contains("Bearer claude-access"))
        XCTAssertEqual(store.sessionProviders, [.cursor, .grokBot])
        XCTAssertEqual(defaults.stringArray(forKey: MobileStore.Keys.sessionProviders), ["cursor", "grokBot"])
        XCTAssertFalse(store.readings.contains { $0.id == "claude" && $0.origin == .thisPhone })
        XCTAssertEqual(store.connectList(now: now).first { $0.provider == .claude }?.action, .needsMac(reason: PhoneConnect.reason(for: .claude)))
    }

    func testTheRetiredSessionPurgeWaitsForProtectedDataAndRunsOnce() async throws {
        let keychain = MemoryKeychain()
        try keychain.store.save(cursorSession(), for: .cursor, now: now)
        try keychain.store.save(PhoneSession(accessToken: "claude-access", refreshToken: "claude-refresh", expiresAt: now.addingTimeInterval(3600),
                                             tokenURL: URL(string: "https://example.invalid/token")!, clientID: "retired-client"), for: .claude, now: now)
        let center = NotificationCenter()
        let runs = RunCount()
        let store = keychain.store
        let purge = RetiredSessionPurge(center: center) {
            _ = store.purgeRetired()
            runs.add()
        }

        purge.start(protectedDataAvailable: false)
        purge.start(protectedDataAvailable: false)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(runs.value, 0)
        XCTAssertNotNil(keychain.store.metadata(for: .claude))

        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        for _ in 0..<200 where runs.value == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(runs.value, 1)
        XCTAssertNil(keychain.store.metadata(for: .claude))
        XCTAssertEqual(keychain.store.session(for: .cursor)?.refreshToken, "cursor-refresh", "Other plans keep their sign-ins")

        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        purge.start(protectedDataAvailable: true)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(runs.value, 1)

        let unlocked = RetiredSessionPurge(center: center) { runs.add() }
        unlocked.start(protectedDataAvailable: true)
        for _ in 0..<200 where runs.value == 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(runs.value, 2)
    }
}

private final class Vendor: Sendable {
    private struct Log {
        var calls: [Provider: Int] = [:]
        var authorizations: Set<String> = []
        var urls: [URL] = []
    }

    private let log = Mutex(Log())
    private let gate: Gate?
    let now: Date
    let grokBotOnPlan: Bool
    let cursorRetryAfter: TimeInterval?

    init(now: Date, grokBotOnPlan: Bool = true, cursorRetryAfter: TimeInterval? = nil, held: Bool = false) {
        self.now = now
        self.grokBotOnPlan = grokBotOnPlan
        self.cursorRetryAfter = cursorRetryAfter
        gate = held ? Gate() : nil
    }

    func calls(_ provider: Provider) -> Int { log.withLock { $0.calls[provider] ?? 0 } }
    var authorizations: Set<String> { log.withLock { $0.authorizations } }
    var urls: [URL] { log.withLock { $0.urls } }

    func release() async {
        await gate?.open()
    }

    func respond(_ provider: Provider, _ request: URLRequest) async -> Result<QuotaSnapshot, ProviderError> {
        let result = answer(provider, request)
        await gate?.wait()
        return result
    }

    func answer(_ provider: Provider, _ request: URLRequest) -> Result<QuotaSnapshot, ProviderError> {
        log.withLock { log in
            log.calls[provider, default: 0] += 1
            log.authorizations.insert(request.value(forHTTPHeaderField: "Authorization") ?? "")
            if let url = request.url, !log.urls.contains(url) { log.urls.append(url) }
        }
        if provider == .cursor, let wait = cursorRetryAfter {
            return .failure(.rateLimited(until: now.addingTimeInterval(wait)))
        }
        if provider == .grokBot, !grokBotOnPlan {
            return .failure(.notEntitled("Grok Bot isn't on this Cursor plan."))
        }
        let window = QuotaWindow(id: "cycle", kind: .billingCycle, title: "This cycle", usedPercent: 40, resetsAt: now.addingTimeInterval(10 * 86_400))
        return Result { try QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: now) }.mapError { _ in .parse }
    }
}

private final class RunCount: Sendable {
    private let count = Mutex(0)
    func add() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

private final class MemoryKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: [String: Any]] = [:]
    private var isLocked = false

    var locked: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }

    private static func key(_ query: [String: Any]) -> String {
        [kSecAttrService, kSecAttrAccount, kSecAttrAccessGroup].map { query[$0 as String] as? String ?? "" }.joined(separator: "|")
    }

    var store: PhoneSessionStore {
        PhoneSessionStore(
            accessGroup: "ABCDE12345.app.tokenroom.ios",
            servicePrefix: "app.tokenroom.tests.mobile-session.",
            recoveryService: "app.tokenroom.tests.mobile-session.recovery",
            keychain: KeychainOperations(
                copy: { query in
                    self.lock.withLock {
                        if self.isLocked { return (errSecInteractionNotAllowed, nil) }
                        guard let item = self.items[Self.key(query)] else { return (errSecItemNotFound, nil) }
                        if query[kSecReturnData as String] as? Bool == true, query[kSecReturnAttributes as String] == nil {
                            return (errSecSuccess, item[kSecValueData as String] as CFTypeRef?)
                        }
                        return (errSecSuccess, item as CFDictionary)
                    }
                },
                add: { attributes in
                    self.lock.withLock {
                        let key = Self.key(attributes)
                        guard self.items[key] == nil else { return errSecDuplicateItem }
                        self.items[key] = attributes
                        return errSecSuccess
                    }
                },
                update: { query, attributes in
                    self.lock.withLock {
                        let key = Self.key(query)
                        guard var item = self.items[key] else { return errSecItemNotFound }
                        item.merge(attributes) { $1 }
                        self.items[key] = item
                        return errSecSuccess
                    }
                },
                delete: { query in
                    self.lock.withLock { self.items.removeValue(forKey: Self.key(query)) == nil ? errSecItemNotFound : errSecSuccess }
                }
            )
        )
    }
}
