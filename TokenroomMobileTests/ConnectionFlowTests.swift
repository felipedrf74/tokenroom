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

    func testUnreadableKeyCanBeCheckedAgainWithoutOpeningAdd() async throws {
        let status = OSAllocatedUnfairLock(initialState: errSecInteractionNotAllowed)
        let metadata = try JSONEncoder().encode(APIKeyStore.Metadata(last4: "demo", addedAt: .now, region: "Max"))
        let prefix = "app.tokenroom.tests.settings."
        let keys = APIKeyStore(servicePrefix: prefix, keychain: .init(copy: { query in
            XCTAssertNil(query[kSecReturnData as String])
            guard query[kSecAttrService as String] as? String == prefix + Provider.copilot.rawValue else {
                return (errSecItemNotFound, nil)
            }
            let result = status.withLock { $0 }
            return (result, result == errSecSuccess ? [kSecAttrGeneric as String: metadata] as CFDictionary : nil)
        }, add: { _ in XCTFail("Unexpected add"); return errSecInteractionNotAllowed },
           update: { _, _ in XCTFail("Unexpected update"); return errSecInteractionNotAllowed },
           delete: { _ in XCTFail("Unexpected delete"); return errSecInteractionNotAllowed }))
        let store = try makeStore(keys: keys)
        let screen = try await HostedScreen(NavigationStack { KeysView(store: store) })
        defer { screen.close() }
        let row = try await HostedScreen.eventually {
            screen.labels.first { $0.contains("GitHub Copilot") && $0.contains("Unavailable") }
        }
        XCTAssertNotNil(row, "\(screen.labels)")
        try await screen.press("GitHub Copilot")
        let retry = try await screen.shows("Try again")
        XCTAssertTrue(retry, "\(screen.labels)")
        XCTAssertFalse(screen.labels.contains("Test and save"))
        XCTAssertFalse(screen.labels.contains("Remove key"))
        XCTAssertFalse(screen.labels.contains("Replace key"))
        guard retry else { return }
        status.withLock { $0 = errSecSuccess }
        try await screen.press("Try again")
        let recovered = try await screen.shows("Replace key")
        XCTAssertTrue(recovered, "\(screen.labels)")
        XCTAssertTrue(screen.labels.contains("Remove key"))
        XCTAssertFalse(screen.labels.contains("Test and save"))
        try await screen.press("Replace key")
        let restoredPlan = try await screen.shows("Plan, Max")
        XCTAssertTrue(restoredPlan)
    }

    func testMissingKeyOffersAddAndOpensTheEntryForm() async throws {
        let store = try makeStore()
        let screen = try await HostedScreen(NavigationStack { KeysView(store: store) })
        defer { screen.close() }
        let add = try await screen.shows("GitHub Copilot, Add")
        XCTAssertTrue(add)
        try await screen.press("GitHub Copilot")
        let canSave = try await screen.shows("Test and save")
        XCTAssertTrue(canSave)
        XCTAssertFalse(screen.labels.contains("Try again"))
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

    private func pressRetry(_ button: String, on screen: HostedScreen, store: MobileStore) async throws {
        let first = store.lastRefresh
        try await screen.press(button)
        let finished = try await HostedScreen.eventually { store.lastRefresh != first && !store.isRefreshing ? true : nil }
        XCTAssertEqual(finished, true, "The button must finish a refresh pass")
    }

    func testUsageAndSettingsButtonsRetryDuringConnectionBackoff() async throws {
        enum Surface: CaseIterable { case emptyUsage, usageNotice, syncDevices }
        for surface in Surface.allCases {
            let reads = OSAllocatedUnfairLock(initialState: 0)
            let items = surface == .usageNotice ? [plan] : []
            let store = try makeStore(canSignIn: true, hasCloud: true, items: items) {
                if reads.withLock({ $0 += 1; return $0 }) == 1 { throw CKError(.networkUnavailable) }
                return .init(sources: [], histories: [:])
            }
            await store.refresh(force: true)
            let screen = surface == .syncDevices
                ? try await HostedScreen(NavigationStack { SyncDevicesView(store: store) })
                : try await HostedScreen(UsageView(store: store, path: .constant([])))
            defer { screen.close() }
            try await pressRetry(surface == .emptyUsage ? "Refresh" : "Try again", on: screen, store: store)
            XCTAssertEqual(reads.withLock { $0 }, 2, "\(surface)")
            XCTAssertEqual(store.relayPhase, .ready, "\(surface)")
        }
    }

    func testRefreshButtonHonorsServerWaitEvenForANetworkError() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let store = try makeStore(canSignIn: true, hasCloud: true) {
            reads.withLock { $0 += 1 }
            throw CKError(.networkFailure, userInfo: [CKErrorRetryAfterKey: 90.0])
        }
        await store.refresh(force: true)
        let screen = try await HostedScreen(UsageView(store: store, path: .constant([])))
        defer { screen.close() }
        try await pressRetry("Refresh", on: screen, store: store)
        XCTAssertEqual(reads.withLock { $0 }, 1)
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

    func testTestAndSaveUsesTheFirstReadingWithoutRequestingItAgain() async throws {
        let store = try await saveFromEditor(status: 200)
        XCTAssertEqual(KeyCheckProtocol.count, 1)
        XCTAssertEqual(store.reading(id: Provider.openrouter.id)?.provider.windows.first?.used, 25)
        let checked = try XCTUnwrap(store.localCheckedAt[.openrouter])
        let gate = KeyFetchGate(defaults: store.preferencesDefaults, lockDirectory: nil)
        XCTAssertTrue(gate.isResting(.openrouter, now: checked.addingTimeInterval(1)))
        XCTAssertFalse(gate.isResting(.openrouter, now: checked.addingTimeInterval(MobileStore.foregroundInterval + 1)))
    }

    func testOnlyTheSavedCredentialInheritsValidationAndItsSpacing() async throws {
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.validation.", keychain: .init(
            copy: { _ in (errSecItemNotFound, nil) }, add: { _ in errSecSuccess },
            update: { _, _ in errSecSuccess }, delete: { _ in errSecSuccess }))
        let store = try makeStore(keys: keys)
        let gate = KeyFetchGate(defaults: store.preferencesDefaults, lockDirectory: nil)
        let checked = Date(timeIntervalSince1970: 1_800_000_000)
        let now = checked.addingTimeInterval(20)
        let attempt = KeyValidationRevision.Attempt(credential: .init(key: "fixture", region: "China"))
        let snapshot = QuotaSnapshot(provider: .moonshot, usedPercent: 25, resetsAt: nil, fetchedAt: checked,
                                     primaryTitle: "Balance", windows: [.init(id: "balance", kind: .pool, title: "Balance", usedPercent: 25, resetsAt: nil)])
        let validation = MobileKeyValidation(provider: .moonshot, attempt: attempt, result: .success(snapshot), checkedAt: checked)
        try await store.saveKey("fixture", for: .moonshot, region: "China", validation: validation, now: now)
        XCTAssertEqual(store.localCheckedAt[.moonshot], checked)
        XCTAssertEqual(gate.lastAttempt(.moonshot), checked)
        XCTAssertTrue(gate.isResting(.moonshot, now: now))
        for (provider, key, region) in [(Provider.moonshot, "replacement", "China"), (.moonshot, "fixture", "Global"), (.zai, "fixture", "China")] {
            try await store.saveKey(key, for: provider, region: region, validation: validation, now: now)
            XCTAssertNil(store.localStatuses[provider])
            XCTAssertFalse(gate.isResting(provider, now: now))
        }
    }

    func testSaveAnywayHonorsTheValidationRetryAfter() async throws {
        let store = try await saveFromEditor(status: 429)
        XCTAssertEqual(KeyCheckProtocol.count, 1)
        let gate = KeyFetchGate(defaults: store.preferencesDefaults, lockDirectory: nil)
        let until = try XCTUnwrap(gate.blockedUntil(.openrouter))
        let attempted = try XCTUnwrap(gate.lastAttempt(.openrouter))
        XCTAssertEqual(until.timeIntervalSince(attempted), 600, accuracy: 1)
        XCTAssertEqual(store.localStatuses[.openrouter], .rateLimited(until: until, cached: nil))
        XCTAssertTrue(gate.isResting(.openrouter, now: until.addingTimeInterval(-1)))
        XCTAssertFalse(gate.isResting(.openrouter, now: until))
    }

    private func saveFromEditor(status: Int) async throws -> MobileStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [KeyCheckProtocol.self]
        KeyCheckProtocol.start(status: status)
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
        defer { TokenroomHTTP.overrideSession(nil) }
        let metadata = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let prefix = "app.tokenroom.tests.editor."
        let keys = APIKeyStore(servicePrefix: prefix, keychain: .init(copy: { query in
            guard query[kSecAttrService as String] as? String == prefix + Provider.openrouter.id,
                  let data = metadata.withLock({ $0 }) else { return (errSecItemNotFound, nil) }
            if query[kSecReturnData as String] as? Bool == true { return (errSecSuccess, Data("fixture".utf8) as NSData) }
            return (errSecSuccess, [kSecAttrGeneric as String: data] as NSDictionary)
        }, add: { _ in errSecInteractionNotAllowed }, update: { _, attributes in
            let data = attributes[kSecAttrGeneric as String] as? Data
            metadata.withLock { $0 = data }
            return errSecSuccess
        }, delete: { _ in errSecSuccess }))
        let store = try makeStore(canSignIn: true, keys: keys)
        let screen = try await HostedScreen(KeyEditorView(store: store, provider: .openrouter))
        defer { screen.close() }
        let field = try await HostedScreen.eventually { screen.elements.compactMap { $0 as? UITextField }.first(where: { $0.isSecureTextEntry }) }
        let input = try XCTUnwrap(field)
        input.insertText("fixture")
        let enabled = try await HostedScreen.eventually {
            screen.elements.first { $0.accessibilityLabel == "Test and save" && !$0.accessibilityTraits.contains(.notEnabled) }
        }
        _ = try XCTUnwrap(enabled)
        try await screen.press("Test and save")
        if status == 429 { try await screen.press("Save anyway") }
        let finished = try await HostedScreen.eventually(within: TokenroomHTTP.fetchBudget) {
            store.lastRefresh != nil && !store.isRefreshing ? true : nil
        }
        XCTAssertEqual(finished, true, "Refresh started: \(store.lastRefresh != nil), still running: \(store.isRefreshing)")
        return store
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

    func testMacGuideExplainsSignInOnlyWhenICloudReportsNoAccount() async throws {
        let store = try makeStore(canSignIn: true, hasCloud: true) { throw CKError(.notAuthenticated) }
        let screen = try await HostedScreen(NavigationStack { ConnectMacView(store: store) })
        defer { screen.close() }
        let reminder = try await screen.shows("Use the same Apple Account on your Mac and this iPhone.")
        XCTAssertTrue(reminder)
        XCTAssertFalse(screen.labels.contains { $0.contains("sign in to iCloud") })

        await store.refresh(force: true)
        XCTAssertEqual(store.relayPhase, .noAccount)
        let signIn = try await screen.shows("On this iPhone, open Settings and sign in to iCloud with the same Apple Account you use on your Mac.")
        XCTAssertTrue(signIn, "\(screen.labels)")
        XCTAssertTrue(screen.labels.contains { $0.contains("right side of the menu bar") && $0.contains("Settings › iPhone & Watch") })
        XCTAssertEqual(OnboardingView.exit(from: store) {}.title, "Not now")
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

private final class KeyCheckProtocol: URLProtocol, @unchecked Sendable {
    private static let state = OSAllocatedUnfairLock(initialState: (status: 0, count: 0))
    static var count: Int { state.withLock { $0.count } }
    static func start(status: Int) { state.withLock { $0 = (status, 0) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let status = Self.state.withLock { state in
            state.count += 1
            return state.count == 1 ? state.status : 503
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Retry-After": "600"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":{"limit":100,"limit_remaining":75}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
