import CloudKit
import os
import Security
import SwiftUI
import XCTest
@testable import TokenroomMobile

@MainActor
final class ConnectionFlowTests: XCTestCase {
    private func makeStore(canSignIn: Bool = false, hasCloud: Bool = false, items: [ReadingCache.Item] = [], keys: APIKeyStore? = nil,
                           contents: @escaping @Sendable () async throws -> CloudRelay.Contents = { .init(sources: [], histories: [:]) }) throws -> MobileStore {
        let suite = "tokenroom.tests.\(Self.self).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        if !items.isEmpty {
            try ReadingCache(savedAt: .now, isSample: false, items: items).save(to: folder.appendingPathComponent(ReadingCache.fileName))
        }
        let sessions = PhoneSessionStore(accessGroup: "tests", keychain: .init(
            copy: { _ in (errSecItemNotFound, nil) }, add: { _ in errSecSuccess },
            update: { _, _ in errSecItemNotFound }, delete: { _ in errSecSuccess }), receiptDirectory: folder)
        return MobileStore(
            defaults: defaults, containerIdentifier: nil, keys: keys ?? MobileFixtureKeychain().keys, directory: folder, connectOnIPhone: true,
            notificationScheduler: { _ in XCTFail("This fixture must not schedule a real notification") },
            allowsExternalEffects: canSignIn, platformEffects: .inert, launchDefaults: defaults, sessions: canSignIn ? sessions : nil,
            relayReads: hasCloud ? MobileRelayReads(accountStatus: { .available }, contents: contents) : nil
        )
    }

    private var plan: ReadingCache.Item {
        ReadingCache.Item(provider: RelayProvider(
            id: "claude", name: "Plan A", shortName: "Plan A", monogram: "P", tint: "#D97757", state: "live", checkedAt: .now, fetchedAt: .now,
            primaryWindowID: "weekly", windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 20, resetsAt: .now.addingTimeInterval(86_400))]
        ), source: "Mac", origin: .mac)
    }

    func testTheAddMenuOffersOnlyWhatThisBuildCanDo() throws {
        XCTAssertEqual(try makeStore().addChoices, [.key], "This build can't keep a sign-in")
        XCTAssertEqual(try makeStore(canSignIn: true).addChoices, [.plan, .key])
    }

    func testRefreshingMissingWidgetProviderOpensItsDetailWhenTheReadingArrives() async throws {
        let envelope = RelayEnvelope(producer: "mac", appVersion: "1", checkedAt: .now, providers: [plan.provider])
        let store = try makeStore(canSignIn: true, hasCloud: true) {
            .init(sources: [.init(id: "mac-fixture", kind: "mac", label: "Mac", modifiedAt: envelope.checkedAt,
                                  envelope: envelope, needsNewerApp: false)], histories: [:])
        }
        let screen = try await HostedScreen(UsageView(store: store, path: .constant(["claude"])))
        defer { screen.close() }
        XCTAssertNil(store.reading(id: "claude"))
        try await screen.press("Refresh usage")
        let detail = try await HostedScreen.eventually {
            screen.labels.contains("Plan A") && !screen.labels.contains("Refresh usage") ? true : nil
        }
        XCTAssertEqual(detail, true, "\(screen.labels)")
    }

    func testMissingWidgetProviderOffersSetupThatWorksForThisBuild() async throws {
        for (id, canSignIn, action, destination) in [
            ("claude", true, "Connect your Mac", "Install Tokenroom on your Mac."),
            ("openai", false, "Connect your Mac", "Install Tokenroom on your Mac."),
            ("openai", true, "Manage plans", "Plans"),
            (XSubscription.extraRoute, true, "Manage plans", "Plans"),
            ("openrouter", false, "Manage API keys", "API keys"),
        ] {
            let store = try makeStore(canSignIn: canSignIn, hasCloud: true, items: id == "claude" ? [] : [plan])
            let screen = try await HostedScreen(UsageView(store: store, path: .constant([id])))
            defer { screen.close() }
            if id == "claude" {
                try await screen.press("Refresh usage")
                let refreshed = try await HostedScreen.eventually { store.relayPhase == .ready && !store.isRefreshing ? true : nil }
                XCTAssertEqual(refreshed, true)
                XCTAssertNil(store.reading(id: id))
            }
            try await screen.press(action)
            let opened = try await screen.shows(destination)
            XCTAssertTrue(opened, "\(id): \(screen.labels)")
        }
    }

    func testLeavingOnboardingWithNothingConnectedAsksForNothing() throws {
        let store = try makeStore()
        var left = 0
        let exit = OnboardingView.exit(from: store) { left += 1 }
        XCTAssertEqual(exit.title, "Not now")
        exit.action()
        XCTAssertEqual(left, 1)
        store.hasOnboarded = true
        XCTAssertFalse(store.asksForNotifications)
        store.sampleMode = true
        XCTAssertFalse(store.hasConnection, "Sample plans aren't a connection")
        XCTAssertFalse(store.asksForNotifications)

        let connected = try makeStore(items: [plan])
        XCTAssertEqual(OnboardingView.exit(from: connected) {}.title, "Done")
        XCTAssertFalse(connected.asksForNotifications, "Onboarding is still on screen")
        connected.hasOnboarded = true
        XCTAssertTrue(connected.asksForNotifications)
    }

    func testSettingsNamesASyncProblemOnItsFirstScreen() async throws {
        let store = try makeStore(hasCloud: true, items: [plan])
        XCTAssertEqual(store.syncStatus(usesDevelopmentCloud: false).needsAttention, false)
        XCTAssertEqual(store.syncStatus(usesDevelopmentCloud: true), .problem("Development cloud"))
        store.record(.cloudRead, .timedOut)
        XCTAssertEqual(store.syncStatus(usesDevelopmentCloud: false), SyncStatus(text: "Checking…"), "An old problem waits for the first check")
        let failing = try makeStore(canSignIn: true, hasCloud: true, items: [plan]) { throw CKError(.networkFailure) }
        await failing.refresh(force: true)
        XCTAssertEqual(failing.syncStatus(usesDevelopmentCloud: true), .problem("Couldn't sync", canRetry: true))
        store.sampleMode = true
        XCTAssertEqual(store.syncStatus(usesDevelopmentCloud: false).needsAttention, false)
    }

    func testSettingsAndItsPageSayTheSameAboutSyncAndFollowItWhileOpen() async throws {
        struct Host: View {
            let store: MobileStore
            @State private var path: [SettingsRoute] = []
            var body: some View { MobileSettingsView(store: store, path: $path) }
        }
        let store = try makeStore(canSignIn: true, hasCloud: true, items: [plan])
        await store.refresh(force: true)
        XCTAssertEqual(store.relayPhase, .ready)
        let root = try await HostedScreen(Host(store: store))
        defer { root.close() }
        let page = try await HostedScreen(NavigationStack { SyncDevicesView(store: store) })
        defer { page.close() }
        func shown(_ text: String) async throws -> Bool {
            try await HostedScreen.eventually {
                root.labels.contains { $0.contains("Sync and devices") && $0.contains(text) }
                    && page.labels.contains { $0.contains("iCloud") && $0.contains(text) } ? true : nil
            } ?? false
        }
        let status = store.syncStatus().text
        let before = try await shown(status)
        XCTAssertTrue(before, status)
        XCTAssertFalse(page.labels.contains("Try again"))

        store.record(.cloudWrite, .timedOut)
        store.record(.backgroundRefresh, .timedOut, at: .now.addingTimeInterval(60))
        let problem = store.syncStatus().text
        XCTAssertEqual(problem, "Couldn't refresh")
        let after = try await shown(problem)
        XCTAssertTrue(after, "\(root.labels) \(page.labels)")
        XCTAssertFalse(page.labels.contains { $0.contains("Connected") })
        let retry = try await page.shows("Try again")
        XCTAssertTrue(retry)

        store.record(.cloudRead, .ok, at: .now.addingTimeInterval(120))
        let cleared = try await shown(status)
        XCTAssertTrue(cleared, "The next read that worked clears it while the page is open")
    }

    private static func cancel(_ refresh: Task<Void, Never>, onceReadBy store: MobileStore) {
        withObservationTracking { _ = store.relayPhase } onChange: {
            MainActor.assumeIsolated {
                if store.relayPhase == .loading { return refresh.cancel() }
                DispatchQueue.main.async { Self.cancel(refresh, onceReadBy: store) }
            }
        }
    }

    func testABackgroundRefreshCutShortAfterItsReadWorkedIsNotAProblem() async throws {
        let store = try makeStore(canSignIn: true, hasCloud: true, items: [plan]) {
            try await Task.sleep(for: .milliseconds(100))
            return .init(sources: [], histories: [:])
        }
        let refresh = Task { await store.backgroundRefresh() }
        Self.cancel(refresh, onceReadBy: store)
        await refresh.value
        XCTAssertEqual(store.relayPhase, .ready)
        XCTAssertEqual(store.syncHealth.entry(.backgroundRefresh)?.code, .timedOut)
        XCTAssertEqual(store.syncStatus(usesDevelopmentCloud: false), SyncStatus(text: "Connected", isConnected: true))
    }

    func testOnboardingAsksForNotificationsOnlyOnceItHasLeftTheScreen() async throws {
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.save.", keychain: .init(
            copy: { _ in (errSecItemNotFound, nil) }, add: { _ in errSecSuccess },
            update: { _, _ in errSecSuccess }, delete: { _ in errSecSuccess }))
        let store = try makeStore(keys: keys)
        let screen = try await HostedScreen(RootView(store: store, news: MobileNews(defaults: store.preferencesDefaults, readCache: { nil })))
        defer { screen.close() }
        let welcome = try await screen.shows("Welcome to Tokenroom")
        XCTAssertTrue(welcome)
        try await store.saveKey("sk-test-1234", for: .openrouter, region: nil)
        let done = try await screen.shows("Done")
        XCTAssertTrue(done)
        XCTAssertFalse(store.asksForNotifications, "Onboarding is still on screen")
        try await screen.press("Done")
        let asked = try await HostedScreen.eventually { store.asksForNotifications ? !screen.labels.contains("Welcome to Tokenroom") : nil }
        XCTAssertEqual(asked, true)
    }

    func testLeavingOnboardingAfterConnectYourMacReadsICloudOnce() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let store = try makeStore(canSignIn: true, hasCloud: true) {
            reads.withLock { $0 += 1 }
            return .init(sources: [], histories: [:])
        }
        let screen = try await HostedScreen(RootView(store: store, news: MobileNews(defaults: store.preferencesDefaults, readCache: { nil })))
        defer { screen.close() }
        try await screen.press("Connect your Mac")
        let steps = try await screen.shows("Install Tokenroom on your Mac.")
        XCTAssertTrue(steps, "\(screen.labels)")
        XCTAssertEqual(reads.withLock { $0 }, 0)
        try await screen.press("Not now")
        let left = try await HostedScreen.eventually { store.hasOnboarded ? true : nil }
        XCTAssertEqual(left, true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(reads.withLock { $0 }, 1)
        XCTAssertEqual(store.relayPhase, .ready)
    }

    func testDeletedDataSaysWhereTheButtonIs() {
        guard case .paused(let message) = RelayErrorPolicy.outcome(for: CKError(.userDeletedZone), defaultRetry: 60) else {
            return XCTFail("Deleted data pauses the relay")
        }
        XCTAssertTrue(message.contains("Delete Tokenroom data from iCloud in Tokenroom on your iPhone, in Settings › Sync and devices"), message)
    }

    func testEveryPageOfTheAddSheetHasDoneAndSettingsDoesNot() async throws {
        let store = try makeStore()
        let pages: [(String, AnyView)] = [
            ("Plans", AnyView(ConnectView(store: store))), ("API keys", AnyView(KeysView(store: store))),
            ("Key", AnyView(KeyEditorView(store: store, provider: .openrouter))), ("Plan", AnyView(PlanSessionView(store: store, provider: .openai))),
            ("Mac", AnyView(ConnectMacView(store: store))),
        ]
        for (name, page) in pages {
            let sheet = try await HostedScreen(NavigationStack { page }.environment(\.sheetExit, SheetExit {}))
            let shown = try await sheet.shows("Done")
            XCTAssertTrue(shown, "\(name) can be closed")
            sheet.close()
        }
        let settings = try await HostedScreen(NavigationStack { KeysView(store: store) })
        let title = try await settings.shows("API keys")
        XCTAssertTrue(title)
        XCTAssertFalse(settings.labels.contains("Done"))
        settings.close()
    }
}
