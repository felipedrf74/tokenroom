import XCTest
@testable import Tokenroom

final class SignInCoordinatorTests: XCTestCase {
    @MainActor
    func testRejectedCopilotEditorLoginIgnoresCLIChangesAndAcceptsAnEditorRetry() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: config) }
        let cli = config.appendingPathComponent("gh/hosts.yml")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        let editor = config.appendingPathComponent("github-copilot")
        try FileManager.default.createDirectory(at: editor, withIntermediateDirectories: true)
        for file in ["apps.json", "hosts.json"] {
            let login = editor.appendingPathComponent(file)
            defer { try? FileManager.default.removeItem(at: login) }
            try Data("github.com:\n    oauth_token: placeholder".utf8).write(to: cli)
            try Data(#"{"github.com":{"oauth_token":"placeholder"}}"#.utf8).write(to: login)
            let original = try XCTUnwrap(CopilotCredentials.sessionStamp(configDirectory: config))
            let launches = Counter()
            var connected: [Provider] = []
            let coordinator = SignInCoordinator(
                readStamp: { _ in
                    if launches.count > 0 { return "unexpected-launch" }
                    return await BlockingIO.run { CopilotCredentials.sessionStamp(configDirectory: config) }
                },
                readUsable: { _ in true },
                launchLogin: { _ in launches.increment() }
            )
            let status = ProviderStatus.expired(Provider.copilot.expiredHint, cached: nil)
            coordinator.statusForProvider = { _ in status }
            coordinator.onConnected = { connected.append($0) }
            await coordinator.signIn(.copilot)?.value
            XCTAssertEqual(launches.count, 0, file)
            guard launches.count == 0 else { continue }
            let card = ProviderCard(provider: .copilot, status: status, signInPhase: coordinator.phase)
            XCTAssertTrue(card.stateReason.contains("your editor"))
            XCTAssertTrue(card.stateReason.contains("Sign In here"))
            XCTAssertFalse(card.stateReason.contains("gh auth login"))
            XCTAssertFalse(coordinator.isWorking(.copilot))
            try Data("github.com:\n    oauth_token: placeholder-replaced".utf8).write(to: cli)
            XCTAssertEqual(CopilotCredentials.sessionStamp(configDirectory: config), original)
            await coordinator.signIn(.copilot)?.value
            XCTAssertTrue(connected.isEmpty)
            try Data(#"{"github.com":{"oauth_token":"placeholder-replaced"}}"#.utf8).write(to: login)
            await coordinator.signIn(.copilot)?.value
            XCTAssertEqual(connected, [.copilot])
            XCTAssertEqual(launches.count, 0)
            XCTAssertEqual(coordinator.phase, .idle)
        }

        let cliStamp = try XCTUnwrap(CopilotCredentials.sessionStamp(configDirectory: config))
        let cliLaunches = Counter()
        var cliConnected: [Provider] = []
        let cliCoordinator = SignInCoordinator(
            readStamp: { _ in cliLaunches.count == 0 ? cliStamp : "replacement" },
            readUsable: { _ in true },
            launchLogin: { _ in cliLaunches.increment() }
        )
        cliCoordinator.statusForProvider = { _ in .expired(Provider.copilot.expiredHint, cached: nil) }
        cliCoordinator.onConnected = { cliConnected.append($0) }
        await cliCoordinator.signIn(.copilot)?.value
        XCTAssertEqual(cliLaunches.count, 1)
        XCTAssertEqual(cliConnected, [.copilot])
    }

    @MainActor
    func testRejectedLoginRequiresAChangedStampBeforeConnecting() async {
        for provider in [Provider.copilot, .devin, .antigravity] {
            let reads = Counter()
            var launched: [Provider] = []
            var connected: [Provider] = []
            let coordinator = SignInCoordinator(
                readStamp: { _ in
                    reads.increment()
                    switch reads.count {
                    case 1, 2: return "rejected"
                    case 3: return nil
                    default: return "replacement"
                    }
                },
                readUsable: { _ in true },
                launchLogin: { launched.append($0) }
            )
            coordinator.statusForProvider = { _ in .expired("Expired", cached: nil) }
            coordinator.onConnected = { connected.append($0) }
            await coordinator.signIn(provider)?.value
            XCTAssertEqual(launched, [provider])
            XCTAssertEqual(reads.count, 4, "\(provider) must wait through unchanged and missing stamps")
            XCTAssertEqual(connected, [provider])
            XCTAssertEqual(coordinator.phase, .idle)
        }
    }

    @MainActor
    func testSignedOutAntigravityOpensLoginEvenWithALocalStamp() async {
        let reads = Counter()
        var launched: [Provider] = []
        let coordinator = SignInCoordinator(
            readStamp: { _ in
                reads.increment()
                return reads.count == 1 ? "signed-out" : "replacement"
            },
            readUsable: { _ in true },
            launchLogin: { launched.append($0) }
        )
        coordinator.statusForProvider = { _ in .signedOut("Sign in") }
        await coordinator.signIn(.antigravity)?.value
        XCTAssertEqual(launched, [.antigravity])
        XCTAssertEqual(reads.count, 2)
    }

    @MainActor
    func testUsableSessionsStillConnectImmediatelyWithoutARejectedStamp() async {
        let coordinator = SignInCoordinator(
            readStamp: { _ in "unchanged" },
            readUsable: { _ in true },
            launchLogin: { XCTFail("Unexpected login for \($0)") }
        )
        coordinator.statusForProvider = { provider in
            switch provider {
            case .copilot, .devin, .antigravity: .unreachable(cached: nil)
            default: .expired("Expired", cached: nil)
            }
        }
        var connected: [Provider] = []
        coordinator.onConnected = { connected.append($0) }
        let providers: [Provider] = [.copilot, .devin, .antigravity, .claude, .grok, .openai, .grokBot, .cursor]
        for provider in providers {
            await coordinator.signIn(provider)?.value
        }
        XCTAssertEqual(connected, providers)
    }

    @MainActor
    func testUsableCursorLoginCanReplaceADatabaseStampWithKeychainOnlyAccess() async {
        let launches = Counter()
        var connected: [Provider] = []
        let coordinator = SignInCoordinator(
            readStamp: { _ in launches.count == 0 ? "database" : nil },
            readUsable: { _ in launches.count > 0 },
            launchLogin: { _ in launches.increment() }
        )
        coordinator.onConnected = { connected.append($0) }
        await coordinator.signIn(.cursor)?.value
        XCTAssertEqual(connected, [.cursor])
    }

    @MainActor
    func testGrokBotPermissionCompletesWithoutRequiringTheLoginFileToChange() async throws {
        let coordinator = SignInCoordinator(readStamp: { _ in "unchanged" }, readUsable: { _ in false }, authorizeGrokBot: { true })
        var connected: [Provider] = []
        coordinator.onConnected = { connected.append($0) }
        await coordinator.signIn(.grokBot)?.value
        XCTAssertEqual(connected, [.grokBot])
        XCTAssertEqual(coordinator.phase, .idle)
    }

    @MainActor
    func testDeniedGrokBotAccessExplainsThePermissionWithoutOpeningAnotherLogin() async {
        let coordinator = SignInCoordinator(readStamp: { _ in "unchanged" }, readUsable: { _ in false }, authorizeGrokBot: { false })
        coordinator.onConnected = { _ in XCTFail("Permission was declined") }
        await coordinator.signIn(.grokBot)?.value
        XCTAssertEqual(coordinator.phase, .failed(.grokBot, GrokBotCredentials.accessHint))
    }

    @MainActor
    func testCancellationDuringGrokBotPermissionCannotCompleteSignIn() async throws {
        let permission = SignInReadProbe()
        let coordinator = SignInCoordinator(readStamp: { _ in "unchanged" }, readUsable: { _ in false }, authorizeGrokBot: { await permission.read() })
        coordinator.onConnected = { _ in XCTFail("Cancelled permission cannot connect") }
        let attempt = try XCTUnwrap(coordinator.signIn(.grokBot))
        await permission.waitUntilStarted()
        coordinator.cancel()
        await permission.release()
        await attempt.value
        XCTAssertEqual(coordinator.phase, .idle)
    }

    @MainActor
    func testACancelledCredentialCheckCannotCompleteASignIn() async throws {
        let reader = SignInReadProbe()
        let coordinator = SignInCoordinator(readStamp: { _ in "fixture-stamp" }, readUsable: { _ in await reader.read() })
        var connected: [Provider] = []
        coordinator.onConnected = { connected.append($0) }
        let attempt = try XCTUnwrap(coordinator.signIn(.cursor))
        await reader.waitUntilStarted()
        XCTAssertEqual(coordinator.phase, .running(.cursor))
        coordinator.cancel()
        await reader.release()
        await attempt.value
        XCTAssertTrue(connected.isEmpty, "A credential read that ignores cancellation cannot announce success")
        XCTAssertEqual(coordinator.phase, .idle)
    }

    @MainActor
    func testAnOldCheckCannotClearANewerProvidersSignIn() async throws {
        let oldReader = SignInReadProbe()
        let newReader = SignInReadProbe()
        let coordinator = SignInCoordinator(
            readStamp: { _ in "fixture-stamp" },
            readUsable: { provider in provider == .cursor ? await oldReader.read() : await newReader.read() }
        )
        var connected: [Provider] = []
        coordinator.onConnected = { connected.append($0) }
        let oldAttempt = try XCTUnwrap(coordinator.signIn(.cursor))
        await oldReader.waitUntilStarted()
        let newAttempt = try XCTUnwrap(coordinator.signIn(.grokBot))
        await newReader.waitUntilStarted()
        await oldReader.release()
        await oldAttempt.value
        XCTAssertTrue(connected.isEmpty)
        XCTAssertEqual(coordinator.phase, .running(.grokBot), "The cancelled attempt must not erase the current phase")
        await newReader.release()
        await newAttempt.value
        XCTAssertEqual(connected, [.grokBot])
        XCTAssertEqual(coordinator.phase, .idle)
    }

    @MainActor
    func testCancellationDuringTheStampDoesNotStartAnotherCredentialRead() async throws {
        let stampReader = SignInReadProbe()
        let usableCalls = Counter()
        let coordinator = SignInCoordinator(
            readStamp: { _ in _ = await stampReader.read(); return "fixture-stamp" },
            readUsable: { _ in usableCalls.increment(); return true }
        )
        let attempt = try XCTUnwrap(coordinator.signIn(.cursor))
        await stampReader.waitUntilStarted()
        coordinator.cancel()
        await stampReader.release()
        await attempt.value
        XCTAssertEqual(usableCalls.count, 0, "Don't begin more credential work after cancellation")
        XCTAssertEqual(coordinator.phase, .idle)
    }

    @MainActor
    private func makeStore(reader: SignInReadProbe) -> QuotaStore {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: 0)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            TestDefaults.remove(name)
            try? FileManager.default.removeItem(at: directory)
        }
        let settings = AppSettings(defaults: defaults)
        settings.setEnabled(.cursor, true)
        settings.setEnabled(.devin, true)
        return QuotaStore(
            settings: settings,
            clients: [],
            cache: SnapshotCache(directory: directory),
            signIn: SignInCoordinator(readStamp: { _ in nil }, readUsable: { _ in await reader.read() })
        )
    }

    @MainActor
    func testDisablingProviderDuringSignInPreventsLateSuccessFromReenablingIt() async throws {
        let reader = SignInReadProbe()
        let store = makeStore(reader: reader)
        let attempt = try XCTUnwrap(store.signIn.signIn(.cursor))
        await reader.waitUntilStarted()
        await store.setEnabled(.cursor, false)?.value
        XCTAssertEqual(store.signIn.phase, .idle)
        await reader.release()
        await attempt.value
        XCTAssertFalse(store.settings.isEnabled(.cursor))
    }

    @MainActor
    func testDisablingAnotherProviderLeavesSignInRunning() async throws {
        let reader = SignInReadProbe()
        let store = makeStore(reader: reader)
        var connected: [Provider] = []
        store.signIn.onConnected = { connected.append($0) }
        let attempt = try XCTUnwrap(store.signIn.signIn(.cursor))
        await reader.waitUntilStarted()
        await store.setEnabled(.devin, false)?.value
        XCTAssertTrue(store.signIn.isWorking(.cursor))
        await reader.release()
        await attempt.value
        XCTAssertEqual(connected, [.cursor])
        XCTAssertFalse(store.settings.isEnabled(.devin))
    }
}

private actor SignInReadProbe {
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var readWaiter: CheckedContinuation<Void, Never>?

    func read() async -> Bool {
        await withCheckedContinuation { continuation in
            readWaiter = continuation
            started = true
            startWaiter?.resume()
            startWaiter = nil
        }
        return true
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func release() {
        readWaiter?.resume()
        readWaiter = nil
    }
}
