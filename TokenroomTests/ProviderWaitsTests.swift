import Synchronization
import XCTest
@testable import Tokenroom

@MainActor
final class ProviderWaitsTests: XCTestCase {
    private final class Answers: ProviderClient, @unchecked Sendable {
        let provider: Provider
        private let lock = NSLock()
        private var result: Result<QuotaSnapshot, ProviderError>
        private var count = 0

        init(_ provider: Provider, _ result: Result<QuotaSnapshot, ProviderError>) {
            self.provider = provider
            self.result = result
        }

        var calls: Int { lock.withLock { count } }
        func answer(_ next: Result<QuotaSnapshot, ProviderError>) { lock.withLock { result = next } }
        func fetch() async -> Result<QuotaSnapshot, ProviderError> {
            lock.withLock {
                count += 1
                return result
            }
        }
    }

    private func makeDefaults() -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: Int.random(in: 0..<1_000_000))
        addTeardownBlock { TestDefaults.remove(name) }
        defaults.set(["cursor", "claude"], forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue), forKey: "knownProviders")
        return defaults
    }

    private func makeFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func snapshot(_ provider: Provider) -> QuotaSnapshot {
        QuotaSnapshot(provider: provider, usedPercent: 40, resetsAt: nil, fetchedAt: .now, primaryTitle: "Weekly",
                      windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 40, resetsAt: nil)])
    }

    private final class Login: Sendable {
        private let state: Mutex<String?>
        private let count = Mutex(0)

        init(_ stamp: String?) { state = Mutex(stamp) }

        var looks: Int { count.withLock { $0 } }
        func change(to stamp: String?) { state.withLock { $0 = stamp } }
        func stamp() -> String? {
            count.withLock { $0 += 1 }
            return state.withLock { $0 }
        }
    }

    private func launch(_ client: any ProviderClient, _ defaults: UserDefaults, _ folder: URL, login: Login? = Login("first login")) -> QuotaStore {
        QuotaStore(settings: AppSettings(defaults: defaults), clients: [client], cache: SnapshotCache(directory: folder),
                   waitLogins: login.map { login in [client.provider: { login.stamp() }] } ?? [:])
    }

    func testAWaitAProviderAskedForSurvivesARelaunch() async throws {
        let defaults = makeDefaults()
        let folder = makeFolder()
        let until = Date().addingTimeInterval(3600)
        await launch(Answers(.cursor, .failure(.rateLimited(until: until))), defaults, folder).refresh(force: true)

        let client = Answers(.cursor, .success(snapshot(.cursor)))
        let store = launch(client, defaults, folder)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 0, "Quitting doesn't end the wait")
        guard case .rateLimited(let shown, _) = store.statuses[.cursor] else {
            return XCTFail("It says why it isn't asking: \(String(describing: store.statuses[.cursor]))")
        }
        XCTAssertEqual(shown.timeIntervalSince(until), 0, accuracy: 1)

        await store.credentialsChanged(for: .cursor)
        XCTAssertEqual(client.calls, 1, "Signing in again ends it")
        let next = Answers(.cursor, .success(snapshot(.cursor)))
        await launch(next, defaults, folder).refresh(force: true)
        XCTAssertEqual(next.calls, 1, "For the next launch too")
    }

    func testAWaitNeverHoldsAnotherLoginAfterARelaunch() async throws {
        for next in ["second login", nil] {
            let defaults = makeDefaults()
            let folder = makeFolder()
            let limited = Answers(.cursor, .failure(.rateLimited(until: Date().addingTimeInterval(3600))))
            await launch(limited, defaults, folder, login: Login("first login")).refresh(force: true)
            let client = Answers(.cursor, .success(snapshot(.cursor)))
            let store = launch(client, defaults, folder, login: Login(next))
            if case .rateLimited = store.statuses[.cursor] { XCTFail("The first frame already shows another login's wait") }
            await store.refresh(force: true)
            XCTAssertEqual(client.calls, 1)
            guard case .live = store.statuses[.cursor] else { return XCTFail("\(String(describing: store.statuses[.cursor]))") }
        }
    }

    func testAWaitIsNotKeptWhenTheLoginChangedDuringTheCallOrCannotBeTold() async throws {
        final class SwitchesLogin: ProviderClient {
            let provider = Provider.cursor
            let login: Login
            init(_ login: Login) { self.login = login }
            func fetch() async -> Result<QuotaSnapshot, ProviderError> {
                login.change(to: "second login")
                return .failure(.rateLimited(until: Date().addingTimeInterval(3600)))
            }
        }
        let defaults = makeDefaults()
        let login = Login("first login")
        await launch(SwitchesLogin(login), defaults, makeFolder(), login: login).refresh(force: true)
        XCTAssertNil(defaults.data(forKey: AppSettings.Keys.providerWaits), "Nobody can say whose wait it is")

        let limited = Answers(.cursor, .failure(.rateLimited(until: Date().addingTimeInterval(3600))))
        let store = launch(limited, defaults, makeFolder(), login: nil)
        await store.refresh(force: true)
        XCTAssertNil(defaults.data(forKey: AppSettings.Keys.providerWaits))
        await store.refresh(force: true)
        XCTAssertEqual(limited.calls, 1, "It still holds while Tokenroom runs")
    }

    private final class Renews: ProviderClient {
        let provider = Provider.cursor
        let file: URL
        let isLate: Bool
        init(_ file: URL, isLate: Bool = false) { self.file = file; self.isLate = isLate }

        func fetch() async -> Result<QuotaSnapshot, ProviderError> {
            let auth = try? await LoginSession().codex(at: file, now: Date(timeIntervalSince1970: 1_800_000_000), persistsRecovery: false)
            guard auth?.accessToken == "access-new" else { return .failure(.unreachable) }
            if isLate { try? Data(contentsOf: file).write(to: file, options: .atomic) }
            return .failure(.rateLimited(until: Date().addingTimeInterval(3600)))
        }
    }

    private func codexLogin() throws -> URL {
        let folder = makeFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("auth.json")
        func part(_ json: String) -> String { Data(json.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") }
        let expired = [part(#"{"alg":"none"}"#), part(#"{"exp":1700000000}"#), "placeholder"].joined(separator: ".")
        try Data(#"{"tokens":{"access_token":"\#(expired)","refresh_token":"refresh-old","id_token":"","account_id":"account-1"},"last_refresh":"2026-01-01T00:00:00.000000Z"}"#.utf8)
            .write(to: file)
        StubURLProtocol.reset()
        StubURLProtocol.handler = { _ in (200, Data(#"{"access_token":"access-new","refresh_token":"refresh-new"}"#.utf8)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
        addTeardownBlock {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }
        return file
    }

    func testAWaitIsKeptWhenTokenroomRenewedThatLoginDuringTheCall() async throws {
        for isLate in [false, true] {
            let defaults = makeDefaults(), folder = makeFolder(), file = try codexLogin()
            func open(_ client: any ProviderClient) -> QuotaStore {
                QuotaStore(settings: AppSettings(defaults: defaults), clients: [client], cache: SnapshotCache(directory: folder),
                           waitLogins: [.cursor: { CredentialReaders.waitLogin(file) }])
            }
            let store = open(Renews(file, isLate: isLate))
            await store.refresh(force: true)
            guard case .rateLimited = store.statuses[.cursor] else { return XCTFail("\(String(describing: store.statuses[.cursor]))") }
            let next = Answers(.cursor, .success(snapshot(.cursor)))
            await open(next).refresh(force: true)
            XCTAssertEqual(next.calls, isLate ? 1 : 0, isLate ? "Someone else wrote the file after the renewal" : "The same login, with the token Tokenroom gave it")
        }
    }

    func testARefusalStaysWithTheLoginItWasGivenTo() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let refusal = RetryWait(until: now.addingTimeInterval(600), recordedAt: now)
        var waits = ProviderWaits()
        waits.record(.cursor, refusal, login: "first login")
        waits.record(.cursor, refusal, login: "second login")
        waits.record(.cursor, refusal, login: nil)
        XCTAssertEqual(waits.holding(at: now) { _ in "first login" }[.cursor], refusal, "Nothing new was asked, so nothing new is known")
        XCTAssertNil(waits.holding(at: now) { _ in "second login" }[.cursor])
        let again = RetryWait(until: now.addingTimeInterval(600), recordedAt: now.addingTimeInterval(1))
        waits.record(.cursor, again, login: "second login")
        XCTAssertEqual(waits.holding(at: now.addingTimeInterval(1)) { _ in "second login" }[.cursor], again)
        waits.record(.cursor, RetryWait(until: now.addingTimeInterval(600), recordedAt: now.addingTimeInterval(2)), login: nil)
        XCTAssertNil(waits.data)
    }

    func testOnlyADigestOfTheLoginIsSaved() async throws {
        let defaults = makeDefaults()
        let limited = Answers(.cursor, .failure(.rateLimited(until: Date().addingTimeInterval(3600))))
        await launch(limited, defaults, makeFolder(), login: Login("first login")).refresh(force: true)
        let saved = try XCTUnwrap(defaults.data(forKey: AppSettings.Keys.providerWaits))
        let text = try XCTUnwrap(String(data: saved, encoding: .utf8))
        XCTAssertFalse(text.contains("first login"))
        XCTAssertTrue(text.contains(TokenroomHTTP.sha256Hex("first login")))
    }

    func testALoginIsLookedAtOnlyAroundACallAndForASavedWait() async throws {
        let defaults = makeDefaults()
        let login = Login("first login")
        let client = Answers(.cursor, .success(snapshot(.cursor)))
        let store = launch(client, defaults, makeFolder(), login: login)
        XCTAssertEqual(login.looks, 0, "No saved wait, nothing to compare")
        await store.refresh(force: true)
        XCTAssertEqual(login.looks, 1)
        client.answer(.failure(.rateLimited(until: Date().addingTimeInterval(3600))))
        await store.refresh(force: true)
        XCTAssertEqual(login.looks, 3, "Before the call and after the refusal")
        await store.refresh(force: true)
        XCTAssertEqual([client.calls, login.looks], [2, 3])
    }

    func testAClockSetBackNeverTurnsAShortWaitIntoALongOne() async throws {
        let ahead = Mutex<TimeInterval>(7200)
        let client = Answers(.cursor, .failure(.rateLimited(until: Date().addingTimeInterval(7260))))
        let store = launch(client, makeDefaults(), makeFolder())
        store.retryClock = { Date().addingTimeInterval(ahead.withLock { $0 }) }
        await store.refresh(force: true)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1, "The minute it was asked to wait")
        ahead.withLock { $0 = 0 }
        client.answer(.success(snapshot(.cursor)))
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 2)
        guard case .live = store.statuses[.cursor] else { return XCTFail("\(String(describing: store.statuses[.cursor]))") }
    }

    func testAClockSetBackNeverHoldsClaudeForHours() async throws {
        let home = makeFolder()
        let bridge = ClaudeStatusLineBridge(claudeDirectory: home.appendingPathComponent(".claude", isDirectory: true),
                                            bridgeDirectory: home.appendingPathComponent("bridge", isDirectory: true))
        let reading = snapshot(.claude)
        let client = ClaudeClient(bridge: bridge, readDirect: { reading })
        let ahead = Date().addingTimeInterval(7200)
        client.state.block(until: ahead.addingTimeInterval(60), at: ahead)
        let answer = await client.fetch()
        XCTAssertEqual(answer, .success(reading))
    }

    func testTheRealLoginsAreComparedByTheirFilesFactsAlone() throws {
        let folder = makeFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("auth.json")
        XCTAssertNil(CredentialReaders.waitLogin(file))
        try Data("first".utf8).write(to: file)
        let modified = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified, .posixPermissions: 0], ofItemAtPath: file.path)
        let first = try XCTUnwrap(CredentialReaders.waitLogin(file), "A file nobody may read still has them")
        XCTAssertEqual(CredentialReaders.waitLogin(file), first)

        try FileManager.default.removeItem(at: file)
        try Data("other".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        XCTAssertNotEqual(CredentialReaders.waitLogin(file), first, "Same size and time, another login")
        XCTAssertEqual(Set(CredentialReaders.waitLogins.keys), [.openai, .grok], "The others can't be told apart without reading the login")
    }

    func testAWrongClockNeverMakesAWaitOutliveWhatTheProviderAskedFor() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func holds(until: TimeInterval, recorded: TimeInterval, at moment: TimeInterval = 0) -> Bool {
            var waits = ProviderWaits()
            waits.record(.cursor, RetryWait(until: now.addingTimeInterval(until), recordedAt: now.addingTimeInterval(recorded)), login: "login")
            return ProviderWaits(data: waits.data).holding(at: now.addingTimeInterval(moment)) { _ in "login" }[.cursor] != nil
        }
        XCTAssertTrue(holds(until: 600, recorded: -60))
        XCTAssertTrue(holds(until: 6 * 3600, recorded: 0), "The longest wait Tokenroom honors")
        XCTAssertFalse(holds(until: 600, recorded: 0, at: 600), "Over")
        XCTAssertFalse(holds(until: 86_400 * 30 + 600, recorded: 86_400 * 30), "Recorded while the clock ran a month ahead")
        XCTAssertFalse(holds(until: 600, recorded: -86_400), "Longer than any wait: the clock was behind when it was recorded")
        XCTAssertTrue(ProviderWaits(data: Data("{".utf8)).holding(at: now) { _ in "login" }.isEmpty)
    }

    func testASuccessfulReadingEndsTheSavedWait() async throws {
        let defaults = makeDefaults()
        var waits = ProviderWaits()
        waits.record(.cursor, RetryWait(until: Date().addingTimeInterval(-1), recordedAt: Date().addingTimeInterval(-60)), login: "login")
        let settings = AppSettings(defaults: defaults)
        settings.providerWaits = waits
        XCTAssertTrue(settings.providerWaits.holding(at: .now) { _ in "login" }.isEmpty)
        let client = Answers(.cursor, .success(snapshot(.cursor)))
        await launch(client, defaults, makeFolder()).refresh(force: true)
        XCTAssertEqual(client.calls, 1)
        XCTAssertNil(defaults.data(forKey: AppSettings.Keys.providerWaits))
    }
}
