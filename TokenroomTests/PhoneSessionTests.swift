import Foundation
import Security
import XCTest
@testable import Tokenroom

final class FakeKeychain: @unchecked Sendable {
    enum Operation: Equatable { case copy, add, update, delete }

    struct Call {
        var operation: Operation
        var query: [String: Any]
        var attributes: [String: Any]?
    }

    private let lock = NSLock()
    private var items: [String: [String: Any]] = [:]
    private(set) var calls: [Call] = []
    var failure: (Operation, [String: Any]) -> OSStatus? = { _, _ in nil }

    private static let identity = [kSecAttrService, kSecAttrAccount, kSecAttrAccessGroup].map { $0 as String }

    private static func key(_ query: [String: Any]) -> String {
        identity.map { query[$0] as? String ?? "" }.joined(separator: "|")
    }

    var operations: KeychainOperations {
        KeychainOperations(
            copy: { self.copy($0) },
            add: { self.add($0) },
            update: { self.update($0, $1) },
            delete: { self.delete($0) }
        )
    }

    func item(service: String, account: String, group: String) -> [String: Any]? {
        lock.withLock { items[[service, account, group].joined(separator: "|")] }
    }

    func put(_ attributes: [String: Any]) {
        lock.withLock { items[Self.key(attributes)] = attributes }
    }

    var count: Int { lock.withLock { items.count } }

    func forgetCalls() { lock.withLock { calls = [] } }

    private func record(_ operation: Operation, _ query: [String: Any], _ attributes: [String: Any]? = nil) -> OSStatus? {
        lock.withLock { calls.append(Call(operation: operation, query: query, attributes: attributes)) }
        return failure(operation, query)
    }

    private func copy(_ query: [String: Any]) -> (status: OSStatus, item: CFTypeRef?) {
        if let status = record(.copy, query) { return (status, nil) }
        guard let item = lock.withLock({ items[Self.key(query)] }) else { return (errSecItemNotFound, nil) }
        if query[kSecReturnData as String] as? Bool == true, query[kSecReturnAttributes as String] == nil {
            return (errSecSuccess, item[kSecValueData as String] as CFTypeRef?)
        }
        return (errSecSuccess, item as CFDictionary)
    }

    private func add(_ attributes: [String: Any]) -> OSStatus {
        if let status = record(.add, attributes) { return status }
        return lock.withLock {
            let key = Self.key(attributes)
            guard items[key] == nil else { return errSecDuplicateItem }
            items[key] = attributes
            return errSecSuccess
        }
    }

    private func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        if let status = record(.update, query, attributes) { return status }
        return lock.withLock {
            let key = Self.key(query)
            guard var item = items[key] else { return errSecItemNotFound }
            item.merge(attributes) { $1 }
            items[key] = item
            return errSecSuccess
        }
    }

    private func delete(_ query: [String: Any]) -> OSStatus {
        if let status = record(.delete, query) { return status }
        return lock.withLock { items.removeValue(forKey: Self.key(query)) == nil ? errSecItemNotFound : errSecSuccess }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

final class PhoneSessionTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { Self.now }
    let group = "ABCDE12345.app.tokenroom.ios"
    let sharedGroup = "ABCDE12345.app.tokenroom.shared"
    static let fixture = Provider.cursor
    var fixture: Provider { Self.fixture }

    private func makeStore(_ keychain: FakeKeychain) -> PhoneSessionStore {
        PhoneSessionStore(
            accessGroup: group,
            servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).session.",
            recoveryService: "app.tokenroom.tests.\(UUID().uuidString).recovery",
            keychain: keychain.operations,
            receiptDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
    }

    private func session(_ marker: String, expiresIn: TimeInterval) -> PhoneSession {
        Self.session(marker, expiresIn: expiresIn)
    }

    private static func session(_ marker: String, expiresIn: TimeInterval) -> PhoneSession {
        PhoneSession(
            accessToken: "access-\(marker)",
            refreshToken: "refresh-\(marker)",
            expiresAt: now.addingTimeInterval(expiresIn),
            tokenURL: URL(string: "https://example.invalid/token")!,
            clientID: "public-test-client"
        )
    }

    func testProductionAllowlistIsThePlansThatSignIn() {
        XCTAssertEqual(PhoneConnect.productionAllowlist, [.openai, .grok, .cursor, .grokBot])
        XCTAssertEqual(PhoneConnect.productionAllowlist, Set(PhoneSignIn.providers), "Widgets compile the literal; keep it equal")
        XCTAssertFalse(PhoneConnect.productionAllowlist.contains(.claude), "Anthropic's terms don't allow other apps to offer a Claude.ai login")
        XCTAssertTrue(PhoneConnect.productionAllowlist.isDisjoint(with: PhoneSessionStore.retiredProviders), "A retired plan is never signed in to")
    }

    func testAClaudeSessionAnEarlierVersionKeptIsDeletedWithNoRequestAndNothingElseTouched() throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("claude", expiresIn: 3600), for: .claude, now: now)
        XCTAssertTrue(store.saveRecovery(session("claude-renewed", expiresIn: 3600), for: .claude))
        var probe = store.query(for: .claude)
        probe[kSecAttrAccount as String] = PhoneSessionStore.probeAccount
        probe[kSecValueData as String] = Data("ok".utf8)
        keychain.put(probe)
        let kept = PhoneConnect.productionAllowlist.sorted { $0.rawValue < $1.rawValue }
        for provider in kept {
            try store.save(session(provider.rawValue, expiresIn: 3600), for: provider, now: now)
            XCTAssertTrue(store.saveRecovery(session("\(provider.rawValue)-renewed", expiresIn: 3600), for: provider))
        }
        keychain.put([
            kSecAttrService as String: "app.tokenroom.key.openrouter",
            kSecAttrAccount as String: "default",
            kSecAttrAccessGroup as String: sharedGroup,
            kSecValueData as String: Data("tr-key".utf8),
        ])
        let before = keychain.count
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }
        let claudeRequests = {
            StubURLProtocol.requests.filter { request in
                let text = [request.url?.absoluteString ?? "", request.value(forHTTPHeaderField: "Authorization") ?? "",
                            String(decoding: request.httpBody ?? Data(), as: UTF8.self)].joined(separator: " ")
                return ["anthropic", "claude"].contains { text.localizedCaseInsensitiveContains($0) }
            }
        }
        let recoveryService = store.recoveryQuery(for: .claude)[kSecAttrService as String] as? String

        for run in 1...2 {
            keychain.forgetCalls()
            XCTAssertTrue(store.purgeRetired(), "Run \(run)")
            XCTAssertFalse(keychain.calls.isEmpty)
            for call in keychain.calls {
                XCTAssertEqual(call.operation, .delete, "Run \(run)")
                let service = call.query[kSecAttrService as String] as? String
                let account = call.query[kSecAttrAccount as String] as? String
                XCTAssertTrue(service == store.service(for: .claude) || (service == recoveryService && account == Provider.claude.rawValue),
                              "Run \(run): \(service ?? "") \(account ?? "")")
                XCTAssertEqual(call.query[kSecAttrAccessGroup as String] as? String, group)
            }
            XCTAssertEqual(keychain.count, before - 3, "Run \(run): the session, its recovery item, and the probe; nothing more")
            XCTAssertNil(keychain.item(service: store.service(for: .claude), account: PhoneSessionStore.account, group: group))
            XCTAssertNil(keychain.item(service: store.service(for: .claude), account: PhoneSessionStore.probeAccount, group: group))
            XCTAssertNil(keychain.item(service: recoveryService ?? "", account: Provider.claude.rawValue, group: group))
            for provider in kept {
                XCTAssertEqual(store.session(for: provider)?.refreshToken, "refresh-\(provider.rawValue)", "Run \(run): \(provider.rawValue)")
                XCTAssertEqual(store.takeRecovery(for: provider)?.refreshToken, "refresh-\(provider.rawValue)-renewed", "Run \(run): \(provider.rawValue)")
            }
            XCTAssertNotNil(keychain.item(service: "app.tokenroom.key.openrouter", account: "default", group: sharedGroup))
            XCTAssertEqual(claudeRequests().count, 0, "Run \(run): no revoke, no renewal, no request")
        }
        XCTAssertNil(store.session(for: .claude))
        XCTAssertNil(store.takeRecovery(for: .claude))
    }

    func testAPurgeNeverTouchesAPlanStillSignedInToAndSaysWhenAnItemStays() throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        for provider in PhoneConnect.productionAllowlist {
            try store.save(session(provider.rawValue, expiresIn: 3600), for: provider, now: now)
        }
        keychain.forgetCalls()
        XCTAssertTrue(store.purgeRetired(Array(PhoneConnect.productionAllowlist)))
        XCTAssertTrue(keychain.calls.isEmpty)
        for provider in PhoneConnect.productionAllowlist {
            XCTAssertEqual(store.session(for: provider)?.refreshToken, "refresh-\(provider.rawValue)", provider.rawValue)
        }
        try store.save(session("claude", expiresIn: 3600), for: .claude, now: now)
        keychain.failure = { operation, _ in operation == .delete ? errSecInteractionNotAllowed : nil }
        XCTAssertFalse(store.purgeRetired())
        keychain.failure = { _, _ in nil }
        XCTAssertNotNil(store.metadata(for: .claude))
        XCTAssertTrue(store.purgeRetired())
        XCTAssertNil(store.metadata(for: .claude))
    }

    func testTheClientRefusesEveryProviderOutsideTheAllowlistWithoutARequest() async {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        let sends = Counter()
        for provider in Provider.allCases where !PhoneConnect.productionAllowlist.contains(provider) {
            try? store.save(session("old", expiresIn: 3600), for: provider, now: now)
            let client = PhoneSessionClient(provider: provider, store: store, request: Self.testRequest) { _ in
                sends.increment()
                return .failure(.parse)
            }
            let result = await client.fetch(now: now)
            XCTAssertEqual(result, .failure(.signedOut(PhoneSessionClient.notAllowed)), provider.rawValue)
        }
        XCTAssertEqual(sends.count, 0, "No request is built for a provider off the allowlist")
    }

    func testTheRefresherNeverPostsForAProviderOutsideTheAllowlist() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 30), for: .devin, now: now)
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store) { _, _ in
            posts.increment()
            return .unavailable
        }
        let outcome = await refresher.renewIfNeeded(.devin, now: now)
        XCTAssertEqual(outcome, .notAllowed)
        XCTAssertEqual(posts.count, 0)
    }

    static let testRequest: PhoneSessionClient.Request = { _, token in
        TokenroomHTTP.request(URL(string: "https://example.invalid/usage")!, token: token)
    }

    func testEverySessionQueryNamesTheAppIdentifierGroup() throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        let query = store.query(for: fixture)
        XCTAssertEqual(query[kSecAttrAccessGroup as String] as? String, group)
        XCTAssertNotEqual(query[kSecAttrAccessGroup as String] as? String, sharedGroup)
        XCTAssertEqual(query[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)

        try store.save(session("s", expiresIn: 3600), for: fixture, now: now)
        _ = store.session(for: fixture)
        _ = store.canReplace(fixture)
        _ = store.saveRecovery(session("n", expiresIn: 7200), for: fixture)
        _ = store.finishFromRecovery(for: fixture)
        store.markRejected(for: fixture, now: now)
        try store.remove(for: fixture)
        XCTAssertFalse(keychain.calls.isEmpty)
        for call in keychain.calls {
            XCTAssertEqual(call.query[kSecAttrAccessGroup as String] as? String, group, "\(call.operation) without the app-id group")
            XCTAssertEqual(call.query[kSecAttrSynchronizable as String] as? Bool, false)
        }
    }

    func testTheAccessGroupFailsClosed() {
        XCTAssertNil(PhoneSessionStore.accessGroup(plistValue: nil, sharedGroup: sharedGroup))
        XCTAssertNil(PhoneSessionStore.accessGroup(plistValue: "", sharedGroup: sharedGroup))
        XCTAssertNil(PhoneSessionStore.accessGroup(plistValue: "$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)", sharedGroup: sharedGroup))
        XCTAssertNil(PhoneSessionStore.accessGroup(plistValue: "ABCDE12345.$(PRODUCT_BUNDLE_IDENTIFIER)", sharedGroup: sharedGroup))
        XCTAssertNil(PhoneSessionStore.accessGroup(plistValue: sharedGroup, sharedGroup: sharedGroup), "Never the widget-shared group")
        XCTAssertEqual(PhoneSessionStore.accessGroup(plistValue: group, sharedGroup: sharedGroup), group)
        XCTAssertEqual(PhoneSessionStore.accessGroup(plistValue: group, sharedGroup: nil), group)
    }

    func testAMissingOrUnfilledPlistValueWritesNothing() {
        let keychain = FakeKeychain()
        for value in [nil, "", "$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)", sharedGroup] as [String?] {
            XCTAssertNil(PhoneSessionStore.make(plistValue: value, sharedGroup: sharedGroup, keychain: keychain.operations))
        }
        XCTAssertTrue(keychain.calls.isEmpty, "No store, so no Keychain call")
        XCTAssertNotNil(PhoneSessionStore.make(plistValue: group, sharedGroup: sharedGroup, keychain: keychain.operations))
    }

    func testAnExchangingSessionDoesNotSendUsageWithTheOldAccessToken() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 3600), for: fixture, now: now)
        XCTAssertTrue(store.setState(.exchanging, for: fixture))
        let sends = Counter()
        let client = PhoneSessionClient(provider: fixture, store: store, allowlist: [fixture], request: Self.testRequest) { _ in
            sends.increment()
            return .failure(.parse)
        }
        let result = await client.fetch(now: now)
        XCTAssertEqual(result, .failure(.signedOut(PhoneSessionClient.needsSignIn)))
        XCTAssertEqual(sends.count, 0)
    }

    func testAnInsecurePhoneUsageEndpointCannotReceiveASessionToken() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 3600), for: fixture, now: now)
        keychain.forgetCalls()
        let sends = Counter()
        let client = PhoneSessionClient(provider: fixture, store: store, allowlist: [fixture], request: { _, token in
            TokenroomHTTP.request(URL(string: "http://example.invalid/usage")!, token: token)
        }) { _ in
            sends.increment()
            return .failure(.parse)
        }
        let result = await client.fetch(now: now)
        XCTAssertEqual(result, .failure(.unreachable))
        XCTAssertEqual(sends.count, 0)
        XCTAssertTrue(keychain.calls.isEmpty, "No credential read is needed for an unsafe endpoint")
    }

    func testASessionAndItsMetadataAreSeparate() throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        XCTAssertNil(store.session(for: fixture))
        try store.save(session("s", expiresIn: 3600), for: fixture, now: now)
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-s")
        XCTAssertEqual(store.metadata(for: fixture), PhoneSessionMetadata(addedAt: now, state: .ready))
        let item = try XCTUnwrap(keychain.item(service: store.service(for: fixture), account: "default", group: group))
        let generic = String(decoding: try XCTUnwrap(item[kSecAttrGeneric as String] as? Data), as: UTF8.self)
        XCTAssertFalse(generic.contains("refresh-s"), "The metadata holds no token")
        XCTAssertFalse(generic.contains("access-s"))
    }

    func testARejectedRefreshClearsOnlyThatSession() throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("claude", expiresIn: 3600), for: .claude, now: now)
        try store.save(session("copilot", expiresIn: 3600), for: .copilot, now: now)
        keychain.put([
            kSecAttrService as String: "app.tokenroom.key.openrouter",
            kSecAttrAccount as String: "default",
            kSecAttrAccessGroup as String: sharedGroup,
            kSecValueData as String: Data("tr-key".utf8),
        ])
        store.markRejected(for: .claude, now: now.addingTimeInterval(60))

        XCTAssertNil(store.session(for: .claude))
        XCTAssertEqual(store.metadata(for: .claude), PhoneSessionMetadata(addedAt: now, state: .rejected), "The item stays, with its date")
        let claude = try XCTUnwrap(keychain.item(service: store.service(for: .claude), account: "default", group: group))
        XCTAssertEqual(claude[kSecValueData as String] as? Data, PhoneSessionStore.rejectedMarker)
        XCTAssertEqual(store.session(for: .copilot)?.refreshToken, "refresh-copilot")
        XCTAssertNotNil(keychain.item(service: "app.tokenroom.key.openrouter", account: "default", group: sharedGroup))
        XCTAssertFalse(keychain.calls.contains { $0.operation == .delete }, "Nothing is deleted")
    }

    func testAKeychainThatWontTakeAWriteStopsTheRefreshBeforeItsPosted() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 60), for: fixture, now: now)
        keychain.forgetCalls()
        keychain.failure = { operation, _ in operation == .update ? errSecInteractionNotAllowed : nil }
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .unavailable
        }
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .preflightFailed)
        XCTAssertEqual(posts.count, 0)
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-old")
        let updates = keychain.calls.filter { $0.operation == .update }
        XCTAssertFalse(updates.isEmpty)
        for call in updates {
            XCTAssertNil(call.attributes?[kSecValueData as String], "Preflight doesn't touch the token bytes")
        }
    }

    func testTheProbeIsDeletedEvenWhenItsAddFails() {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        keychain.failure = { operation, query in
            operation == .add && query[kSecAttrAccount as String] as? String == PhoneSessionStore.probeAccount ? errSecInteractionNotAllowed : nil
        }
        XCTAssertFalse(store.canReplace(fixture))
        XCTAssertTrue(keychain.calls.contains { $0.operation == .delete && $0.query[kSecAttrAccount as String] as? String == PhoneSessionStore.probeAccount })
        keychain.failure = { _, _ in nil }
        XCTAssertTrue(store.canReplace(fixture))
        XCTAssertEqual(keychain.count, 0, "No probe is left behind")
        let probe = keychain.calls.first { $0.operation == .add }
        XCTAssertEqual(probe?.query[kSecValueData as String] as? Data, Data("ok".utf8), "The probe never holds a token")
    }

    func testAProbeThatCantBeDeletedMeansNo() {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        keychain.failure = { operation, _ in operation == .delete ? errSecInteractionNotAllowed : nil }
        XCTAssertFalse(store.canReplace(fixture))
    }

    func testARenewalStoresTheNewGrantAndMarksItReady() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 120), for: fixture, now: now)
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, old in
            XCTAssertEqual(old.refreshToken, "refresh-old")
            XCTAssertEqual(store.metadata(for: Self.fixture)?.state, .exchanging, "Marked before the request")
            return .granted(Self.session("new", expiresIn: 3600))
        }
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .refreshed)
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-new")
        XCTAssertEqual(store.metadata(for: fixture), PhoneSessionMetadata(addedAt: now, state: .ready))
        XCTAssertNil(store.takeRecovery(for: fixture), "The recovery item is deleted")
    }

    func testATokenNotNearExpiryIsNotRenewed() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: PhoneSessionRefresher.lead + 60), for: fixture, now: now)
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .unavailable
        }
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .notDue)
        XCTAssertEqual(posts.count, 0)
    }

    func testAFailedRecoveryWriteIsRetriedWithoutPostingAgain() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 60), for: fixture, now: now)
        let posts = Counter()
        let recoveryWrites = Counter()
        var failingWrites = PhoneSessionRefresher.writeAttempts + 1
        keychain.failure = { operation, query in
            guard query[kSecAttrService as String] as? String == store.recoveryService, operation == .add || operation == .update else { return nil }
            if operation == .update { return nil }
            recoveryWrites.increment()
            if failingWrites > 0 {
                failingWrites -= 1
                return errSecInteractionNotAllowed
            }
            return nil
        }
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .granted(Self.session("new", expiresIn: 3600))
        }
        let first = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(first, .pendingWrite)
        XCTAssertEqual(recoveryWrites.count, PhoneSessionRefresher.writeAttempts, "The write was retried")
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-old")

        let second = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(second, .refreshed)
        XCTAssertEqual(posts.count, 1, "The grant in memory is written; the refresh token isn't sent again")
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-new")
        XCTAssertEqual(store.metadata(for: fixture)?.state, .ready)
    }

    func testARenewalNotStoredYetIsntASignInAgain() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 120), for: fixture, now: now)
        var failingWrites = PhoneSessionRefresher.writeAttempts
        keychain.failure = { operation, query in
            guard query[kSecAttrService as String] as? String == store.recoveryService, operation == .add else { return nil }
            guard failingWrites > 0 else { return nil }
            failingWrites -= 1
            return errSecInteractionNotAllowed
        }
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .granted(Self.session("new", expiresIn: 3600))
        }
        let tokens = LockedBox<[String]>([])
        let client = PhoneSessionClient(provider: fixture, store: store, allowlist: [fixture], request: Self.testRequest) { request in
            tokens.value.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 30, resetsAt: Self.now.addingTimeInterval(86_400))
            return Result { try QuotaSnapshot.headlined(by: [window], provider: Self.fixture, fetchedAt: Self.now) }.mapError { _ in .parse }
        }
        let reader = PhoneSessionReader(client: client, refresher: refresher)

        let first = await reader.read(now: now)
        XCTAssertEqual(first, .failure(.unreachable), "Renewed but not stored: try later, not sign in again")
        XCTAssertEqual(tokens.value, [], "No usage call mid-renewal")
        let second = await reader.read(now: now)
        XCTAssertNoThrow(try second.get())
        XCTAssertEqual(posts.count, 1, "The grant in memory is written; no second token request")
        XCTAssertEqual(tokens.value, ["Bearer access-new"])
    }

    func testARelaunchMidExchangeWithoutARecoveryItemIsRejectedWithoutPosting() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 60), for: fixture, now: now)
        XCTAssertTrue(store.setState(.exchanging, for: fixture))
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .granted(Self.session("new", expiresIn: 3600))
        }
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .rejected)
        XCTAssertEqual(posts.count, 0, "The old refresh token may already be rotated")
        XCTAssertNil(store.session(for: fixture))
        XCTAssertEqual(store.metadata(for: fixture)?.state, .rejected)
    }

    func testARecoveryItemThatCantBeReadNowIsntTakenForAMissingOne() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 60), for: fixture, now: now)
        XCTAssertTrue(store.setState(.exchanging, for: fixture))
        XCTAssertTrue(store.saveRecovery(session("new", expiresIn: 3600), for: fixture))
        let locked = LockedBox(true)
        keychain.failure = { operation, query in
            guard locked.value, operation == .copy, query[kSecAttrService as String] as? String == store.recoveryService else { return nil }
            return errSecInteractionNotAllowed
        }
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .granted(Self.session("other", expiresIn: 3600))
        }
        XCTAssertEqual(store.recoveryLookup(for: fixture), .unreadable)
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .unreadable)
        XCTAssertEqual(store.metadata(for: fixture)?.state, .exchanging, "Not rejected")
        XCTAssertEqual(posts.count, 0, "And the old refresh token isn't sent")
        let client = PhoneSessionClient(provider: fixture, store: store, allowlist: [fixture], request: Self.testRequest) { _ in
            XCTFail("No usage call mid-renewal")
            return .failure(.parse)
        }
        let reading = await PhoneSessionReader(client: client, refresher: refresher).read(now: now)
        XCTAssertEqual(reading, .failure(.unreachable), "Try later, not sign in again")
        locked.value = false
        let next = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(next, .recovered)
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-new")
        XCTAssertEqual(store.metadata(for: fixture)?.state, .ready)
        XCTAssertEqual(store.recoveryLookup(for: fixture), .none)
        XCTAssertEqual(posts.count, 0)
    }

    func testUndecodableRecoveryRejectsButTemporaryKeychainFailuresWait() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 60), for: fixture, now: now)
        XCTAssertTrue(store.setState(.exchanging, for: fixture))
        XCTAssertTrue(store.saveRecovery(session("new", expiresIn: 3600), for: fixture))
        keychain.failure = { operation, query in
            guard operation == .copy, query[kSecAttrService as String] as? String == store.recoveryService else { return nil }
            return errSecDecode
        }
        XCTAssertEqual(store.recoveryLookup(for: fixture), .none)
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .unavailable
        }
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .rejected)
        XCTAssertEqual(store.metadata(for: fixture)?.state, .rejected)
        XCTAssertEqual(posts.count, 0)
        keychain.failure = { operation, query in
            guard operation == .copy, query[kSecAttrService as String] as? String == store.recoveryService else { return nil }
            return errSecInteractionNotAllowed
        }
        XCTAssertEqual(store.recoveryLookup(for: fixture), .unreadable, "Locked: asked again later")
        keychain.failure = { operation, _ in operation == .copy ? errSecNotAvailable : nil }
        XCTAssertEqual(store.recoveryLookup(for: fixture), .unreadable)
    }

    func testAForcedRenewalHeldBackByABusyHostIsAllowedAMinuteLater() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 90), for: fixture, now: now)
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return posts.count == 1 ? .notDispatched : .granted(Self.session("new", expiresIn: 3600))
        }
        let busy = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(busy, .unavailable)
        let held = await refresher.renewIfNeeded(fixture, now: now.addingTimeInterval(10), force: true)
        XCTAssertEqual(held, .unavailable)
        XCTAssertEqual(posts.count, 1, "Held back by the minute")
        let later = await refresher.renewIfNeeded(fixture, now: now.addingTimeInterval(PhoneSessionRefresher.retrySpacing + 10), force: true)
        XCTAssertEqual(later, .refreshed, "After the minute, not after an hour")
        XCTAssertEqual(posts.count, 2)
    }

    func testARelaunchMidExchangeFinishesFromTheRecoveryItem() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 60), for: fixture, now: now)
        XCTAssertTrue(store.setState(.exchanging, for: fixture))
        XCTAssertTrue(store.saveRecovery(session("new", expiresIn: 3600), for: fixture))
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .unavailable
        }
        let outcome = await refresher.recover(fixture, now: now)
        XCTAssertEqual(outcome, .recovered)
        XCTAssertEqual(posts.count, 0)
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-new")
        XCTAssertEqual(store.metadata(for: fixture)?.state, .ready)
        XCTAssertNil(store.takeRecovery(for: fixture))
    }

    func testAProvenUndispatchedRequestLeavesTheSessionReady() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 90), for: fixture, now: now)
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in .notDispatched }
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .unavailable)
        XCTAssertEqual(store.session(for: fixture)?.refreshToken, "refresh-old")
        XCTAssertEqual(store.metadata(for: fixture)?.state, .ready)
    }

    func testAnAmbiguousTokenResponseCannotReplayThePreviousRefreshToken() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 90), for: fixture, now: now)
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in
            posts.increment()
            return .unavailable
        }
        let first = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(first, .unavailable)
        XCTAssertEqual(store.metadata(for: fixture)?.state, .exchanging)
        let second = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(second, .rejected)
        XCTAssertEqual(posts.count, 1, "A lost grant response may already have rotated the old token")
        XCTAssertNil(store.session(for: fixture))
    }

    func testAnInvalidGrantMarksTheSessionRejected() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 90), for: fixture, now: now)
        let refresher = PhoneSessionRefresher(store: store, allowlist: [fixture]) { _, _ in .rejected }
        let outcome = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(outcome, .rejected)
        XCTAssertNil(store.session(for: fixture))
        XCTAssertEqual(store.metadata(for: fixture)?.state, .rejected)
    }

    func testBudgetRefusalLeavesBothExpiredAndLate401SessionsAvailableImmediately() async throws {
        for lifetime in [30.0, 3600] {
            let store = makeStore(FakeKeychain())
            try store.save(session("old", expiresIn: lifetime), for: fixture, now: now)
            let posts = Counter()
            let sends = Counter()
            let refresher = PhoneSessionRefresher(store: store) { _, _ in
                posts.increment()
                return .granted(Self.session("new", expiresIn: 3600))
            }
            let client = PhoneSessionClient(provider: fixture, store: store) { _ in
                sends.increment()
                return .failure(posts.count == 0 ? .expired("401") : .rateLimited(until: Self.now.addingTimeInterval(600)))
            }
            let reader = PhoneSessionReader(client: client, refresher: refresher)
            let check = await reader.check(now: now, deadline: ContinuousClock().now.advanced(by: .seconds(10)))
            guard case .deferred = check else { return XCTFail("No time for an exchange") }
            XCTAssertEqual(posts.count, 0)
            XCTAssertEqual(sends.count, lifetime == 30 ? 0 : 1)
            XCTAssertEqual(store.metadata(for: fixture), PhoneSessionMetadata(addedAt: now, state: .ready))
            let result = await reader.read(now: now)
            XCTAssertEqual(result, .failure(.rateLimited(until: now.addingTimeInterval(600))))
            XCTAssertEqual(posts.count, 1)
            let cooldown = await refresher.renewIfNeeded(fixture, now: now, force: true)
            XCTAssertEqual(cooldown, lifetime == 30 ? .refreshed : .notDue)
        }
    }

    func testAnAlreadyStartedExchangeDrainsAfterCallerCancellation() async throws {
        let store = makeStore(FakeKeychain())
        try store.save(session("old", expiresIn: 30), for: fixture, now: now)
        let posts = Counter()
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let refresher = PhoneSessionRefresher(store: store) { _, _ in
            posts.increment()
            started.continuation.yield()
            for await _ in release.stream { break }
            XCTAssertFalse(Task.isCancelled)
            return .granted(Self.session("new", expiresIn: 3600))
        }
        let provider = Self.fixture
        let date = Self.now
        let caller = Task { @Sendable in
            let deadline = ContinuousClock().now.advanced(by: .seconds(20))
            return await refresher.renewIfNeeded(provider, now: date, deadline: deadline)
        }
        for await _ in started.stream { break }
        caller.cancel()
        release.continuation.yield()
        await refresher.drain()
        XCTAssertEqual(store.session(for: fixture), session("new", expiresIn: 3600))
        XCTAssertNil(store.takeRecovery(for: fixture))
        let outcome = await caller.value
        XCTAssertEqual(outcome, .refreshed)
        XCTAssertEqual(posts.count, 1)
    }

    func testOrdinaryRefusalHoldsBothCursorPlansAcrossRelaunchButAllowsUsage() async throws {
        let store = makeStore(FakeKeychain())
        try store.save(session("old", expiresIn: 150), for: fixture, now: now)
        let posts = Counter()
        let post: PhoneSessionRefresher.Post = { _, _ in
            posts.increment()
            return posts.count == 1 ? .temporaryRefusal(until: Self.now.addingTimeInterval(600)) : .granted(Self.session("new", expiresIn: 3600))
        }
        let initial = PhoneSessionRefresher(store: store, post: post)
        let busy = await initial.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(busy, .unavailable)
        XCTAssertEqual(store.metadata(for: fixture)?.retryAt, now.addingTimeInterval(600))
        let reopened = PhoneSessionRefresher(store: store, post: post)
        let client = PhoneSessionClient(provider: .grokBot, store: store) { _ in
            let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 30, resetsAt: nil)
            return Result { try QuotaSnapshot.headlined(by: [window], provider: .grokBot, fetchedAt: Self.now) }.mapError { _ in .parse }
        }
        let read = await PhoneSessionReader(client: client, refresher: reopened).read(now: now)
        XCTAssertNoThrow(try read.get())
        for force in [true, false] {
            let held = await reopened.renewIfNeeded(fixture, now: now.addingTimeInterval(599), force: force)
            XCTAssertEqual(held, .unavailable)
        }
        XCTAssertEqual(posts.count, 1)
        let ready = await reopened.renewIfNeeded(fixture, now: now.addingTimeInterval(600))
        XCTAssertEqual(ready, .refreshed)
        XCTAssertNil(store.metadata(for: fixture)?.retryAt)
        XCTAssertEqual(posts.count, 2)
    }

    func testForcedBusyHoldPrecedesForcedCooldownEvenAfterRestart() async throws {
        for wait in [600.0, 7200] {
            let store = makeStore(FakeKeychain())
            try store.save(session("old", expiresIn: 9000), for: fixture, now: now)
            let posts = Counter()
            let post: PhoneSessionRefresher.Post = { _, _ in
                posts.increment()
                return .temporaryRefusal(until: Self.now.addingTimeInterval(wait))
            }
            let warm = PhoneSessionRefresher(store: store, post: post)
            let client = PhoneSessionClient(provider: .grokBot, store: store) { _ in .failure(.expired("401")) }
            let until = now.addingTimeInterval(max(wait, 3600))
            for refresher in [warm, warm, PhoneSessionRefresher(store: store, post: post)] {
                let read = await PhoneSessionReader(client: client, refresher: refresher).read(now: now)
                XCTAssertEqual(read, .failure(.unreachable))
                XCTAssertEqual(store.metadata(for: fixture)?.retryAt, until)
                let held = await refresher.renewIfNeeded(fixture, now: until.addingTimeInterval(-1), force: true)
                XCTAssertEqual(held, .unavailable)
            }
            XCTAssertEqual(posts.count, 1)
            try await warm.replace(fixture, with: session("new", expiresIn: 30), now: now)
            XCTAssertNil(store.metadata(for: fixture)?.retryAt)
            _ = await warm.renewIfNeeded(fixture, now: now, force: true)
            XCTAssertEqual(posts.count, 2)
        }
    }

    func testUnsentForcedExchangeWaitsOneMinuteAndForcedSuccessAllowsNormalExpiry() async throws {
        let store = makeStore(FakeKeychain())
        try store.save(session("old", expiresIn: 3600), for: fixture, now: now)
        let posts = Counter()
        let refresher = PhoneSessionRefresher(store: store) { _, _ in
            posts.increment()
            return posts.count == 1 ? .notDispatched : .granted(Self.session("new", expiresIn: 180))
        }
        for second in [0.0, 59] {
            let held = await refresher.renewIfNeeded(fixture, now: now.addingTimeInterval(second), force: true)
            XCTAssertEqual(held, .unavailable)
        }
        XCTAssertEqual(posts.count, 1)
        let retry = now.addingTimeInterval(60)
        let forced = await refresher.renewIfNeeded(fixture, now: retry, force: true)
        XCTAssertEqual(forced, .refreshed)
        let normal = await refresher.renewIfNeeded(fixture, now: retry)
        XCTAssertEqual(normal, .refreshed)
        XCTAssertEqual(posts.count, 3)
    }

    func testPendingRefusalBlocksUsageOnFirstWriteAndRelaunchUntilRepaired() async throws {
        for forced in [false, true] {
            let keychain = FakeKeychain()
            let store = makeStore(keychain)
            defer { try? FileManager.default.removeItem(at: store.receiptDirectory) }
            let old = session("old", expiresIn: forced ? 3600 : 120)
            try store.save(old, for: fixture, now: now)
            let posts = Counter()
            let sends = Counter()
            let failures = Counter()
            let blocked = LockedBox(true)
            keychain.failure = { operation, _ in
                guard operation == .update, posts.count > 0, blocked.value else { return nil }
                failures.increment()
                return errSecInteractionNotAllowed
            }
            let post: PhoneSessionRefresher.Post = { _, _ in
                posts.increment()
                return .temporaryRefusal(until: Self.now.addingTimeInterval(600))
            }
            let client = PhoneSessionClient(provider: .grokBot, store: store) { _ in
                sends.increment()
                return .failure(.expired("401"))
            }
            let original = PhoneSessionReader(client: client, refresher: PhoneSessionRefresher(store: store, post: post))
            let first = await original.read(now: now)
            XCTAssertEqual(first, .failure(.unreachable))
            XCTAssertEqual(failures.count, PhoneSessionRefresher.writeAttempts)
            XCTAssertEqual(store.metadata(for: fixture)?.state, .exchanging)
            let receipt = try XCTUnwrap(store.receipt(for: fixture))
            XCTAssertEqual(receipt.exchangeID, store.metadata(for: fixture)?.exchangeID)
            XCTAssertEqual(receipt.retryAt, now.addingTimeInterval(forced ? 3600 : 600))
            let bytes = try Data(contentsOf: store.receiptURL(for: fixture))
            let contents = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(Set(contents.keys), ["exchangeID", "retryAt"])
            let restarted = PhoneSessionRefresher(store: store, post: post)
            let reopened = PhoneSessionReader(client: client, refresher: restarted)
            let second = await reopened.read(now: now)
            XCTAssertEqual(second, .failure(.unreachable))
            let pending = await restarted.renewIfNeeded(fixture, now: now, force: true)
            XCTAssertEqual(pending, .pendingWrite)
            XCTAssertEqual(sends.count, forced ? 1 : 0)
            XCTAssertEqual(posts.count, 1)
            XCTAssertEqual(store.session(for: fixture), old)
            XCTAssertEqual(store.metadata(for: fixture)?.state, .exchanging)
            blocked.value = false
            let repaired = await restarted.recover(fixture, now: now)
            XCTAssertEqual(repaired, .unavailable)
            XCTAssertEqual(store.metadata(for: fixture), PhoneSessionMetadata(addedAt: now, state: .ready, retryAt: receipt.retryAt))
            XCTAssertNil(try store.receipt(for: fixture))
            let after = await reopened.read(now: now)
            XCTAssertEqual(after, .failure(.unreachable))
            XCTAssertEqual(sends.count, forced ? 2 : 1)
            XCTAssertEqual(posts.count, 1)
        }
    }

    func testUnreadableReceiptBlocksAmbiguousRecoveryAndOldReceiptCannotRepairANewExchange() async throws {
        let store = makeStore(FakeKeychain())
        defer { try? FileManager.default.removeItem(at: store.receiptDirectory) }
        try store.save(session("old", expiresIn: 30), for: fixture, now: now)
        let id = UUID()
        let receipt = PhoneRenewalReceipt(exchangeID: id, retryAt: now.addingTimeInterval(600))
        XCTAssertTrue(store.setState(.exchanging, for: fixture, exchangeID: id))
        try store.saveReceipt(receipt, for: fixture)
        try Data([0]).write(to: store.receiptURL(for: fixture))
        let refresher = PhoneSessionRefresher(store: store) { _, _ in
            XCTFail("No replay")
            return .unavailable
        }
        let client = PhoneSessionClient(provider: fixture, store: store) { _ in
            XCTFail("No usage")
            return .failure(.parse)
        }
        let result = await PhoneSessionReader(client: client, refresher: refresher).read(now: now)
        XCTAssertEqual(result, .failure(.unreachable))
        XCTAssertEqual(store.metadata(for: fixture)?.state, .exchanging)
        try await refresher.replace(fixture, with: session("new", expiresIn: 30), now: now)
        try store.saveReceipt(receipt, for: fixture)
        XCTAssertTrue(store.setState(.exchanging, for: fixture, exchangeID: UUID()))
        let ambiguous = await refresher.renewIfNeeded(fixture, now: now)
        XCTAssertEqual(ambiguous, .rejected)
        XCTAssertEqual(store.metadata(for: fixture)?.state, .rejected)
    }

    func testKeychainDenialIsTransientAtMetadataAndSessionReads() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(session("old", expiresIn: 30), for: fixture, now: now)
        let refresher = PhoneSessionRefresher(store: store) { _, _ in
            XCTFail("Unreadable credentials")
            return .unavailable
        }
        let client = PhoneSessionClient(provider: fixture, store: store) { _ in
            XCTFail("Unreadable credentials")
            return .failure(.parse)
        }
        for attribute in [kSecReturnAttributes, kSecReturnData] {
            keychain.failure = { operation, query in
                operation == .copy && query[attribute as String] != nil ? errSecInteractionNotAllowed : nil
            }
            let renewal = await refresher.renewIfNeeded(fixture, now: now)
            XCTAssertEqual(renewal, .unreadable)
            let usage = await client.fetch(now: now)
            XCTAssertEqual(usage, .failure(.unreachable))
            if attribute as String == kSecReturnAttributes as String {
                let recovery = await refresher.recover(fixture, now: now)
                XCTAssertEqual(recovery, .unreadable)
            }
        }
    }

    func testGrokBot403DoesNotEstablishMissingEntitlement() async throws {
        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: config))
        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }
        let request = URLRequest(url: URL(string: "https://example.invalid/usage")!)
        StubURLProtocol.handler = { _ in (403, Data()) }
        let send = PhoneSessionClient.live(.grokBot)
        let forbidden = await send(request)
        XCTAssertEqual(forbidden, .failure(.unreachable))
        StubURLProtocol.handler = { _ in (200, Data(#"{"hasNonZeroIncludedLimit":false}"#.utf8)) }
        let explicit = await send(request)
        guard case .failure(.notEntitled) = explicit else { return XCTFail("Explicit missing entitlement") }
    }

    func testPhoneCodexLiveFetchesBankedResetExpiriesAndTriggersExpiringAlert() async throws {
        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: config))
        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }

        let expiry = Date().addingTimeInterval(24 * 3600)
        let expiryISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(expiry)
        let usageBody = Data(#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":37,"limit_window_seconds":604800}},"rate_limit_reset_credits":{"applicable_available_count":2,"available_count":2}}"#.utf8)
        let creditsBody = Data(#"{"credits":[{"expires_at":"\#(expiryISO)","is_supported_by_plan":true}]}"#.utf8)
        StubURLProtocol.handler = { request in
            if request.url?.path == "/backend-api/wham/rate-limit-reset-credits" {
                return (200, creditsBody)
            }
            return (200, usageBody)
        }

        let request = try XCTUnwrap(PhoneSignIn.usageRequest(provider: .openai, accessToken: "tok-phone-codex"))
        let send = PhoneSessionClient.live(.openai)
        let first = try await send(request).get()
        XCTAssertEqual(first.banked?.available, 2)
        XCTAssertEqual(first.banked?.expiries.count, 1)
        XCTAssertEqual(first.banked?.expiries.first?.timeIntervalSince1970 ?? 0, expiry.timeIntervalSince1970, accuracy: 1)

        let reading = RelayProvider(provider: .openai, status: .live(first), checkedAt: first.fetchedAt)
        let alerts = AlertRules.alerts(
            previous: reading,
            current: reading,
            preferences: AlertPreferences(),
            now: first.fetchedAt
        )
        XCTAssertTrue(alerts.contains { $0.kind == .bankedExpiring }, "iPhone Codex should generate banked-reset expiring alerts")

        let callsBeforeSecond = StubURLProtocol.requests.count
        let second = try await send(request).get()
        XCTAssertEqual(second.banked?.expiries.count, 1)
        XCTAssertEqual(StubURLProtocol.requests.count - callsBeforeSecond, 1, "Second poll reuses cached reset-credit expiries")
    }

    func testSessionMaterialNeverReachesARecordOrTheWatch() async throws {
        let accessMarker = "TRSESSIONACCESSQ7"
        let refreshMarker = "TRSESSIONREFRESHQ7"
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(PhoneSession(accessToken: accessMarker, refreshToken: refreshMarker, expiresAt: now.addingTimeInterval(3600),
                                    tokenURL: URL(string: "https://example.invalid/token")!, clientID: "public-test-client"),
                       for: fixture, now: now)
        let authorization = LockedBox<String?>(nil)
        let client = PhoneSessionClient(provider: fixture, store: store, allowlist: [fixture], request: Self.testRequest) { request in
            authorization.value = request.value(forHTTPHeaderField: "Authorization")
            let window = QuotaWindow(id: "cycle", kind: .billingCycle, title: "This cycle", usedPercent: 40, resetsAt: Self.now.addingTimeInterval(86_400))
            return Result { try QuotaSnapshot.headlined(by: [window], provider: Self.fixture, fetchedAt: Self.now) }.mapError { _ in .parse }
        }
        let snapshot = try await client.fetch(now: now).get()
        XCTAssertEqual(authorization.value, "Bearer \(accessMarker)", "The session is used for the request")

        let history = await MainActor.run { () -> RelayHistory in
            let store = HistoryStore(directory: nil)
            store.record(snapshot, now: Self.now)
            return store.relayHistory(for: [Self.fixture])
        }
        XCTAssertFalse(history.series.isEmpty, "The history checked below holds the reading")
        let provider = RelayProvider(provider: fixture, status: .live(snapshot), checkedAt: now)
        let envelope = RelayEnvelope(producer: "iphone", appVersion: "1", checkedAt: now, providers: [provider])
        let cache = ReadingCache(savedAt: now, isSample: false, items: [ReadingCache.Item(provider: provider, source: "This iPhone", history: history.series, origin: .thisPhone)])
        var calm = provider, busy = provider
        calm.windows[0].used = 10
        busy.windows[0].used = 85
        let alerts = AlertRules.alerts(previous: calm, current: busy, preferences: AlertPreferences(), now: now)
        XCTAssertFalse(alerts.isEmpty)
        let events = alerts.map { [$0.id, $0.provider, $0.title, $0.body, $0.key, $0.shownKey].joined(separator: "|") }
        let cacheData = try RelayEnvelope.encoder.encode(cache)
        let context = WatchHandoff.context(readings: cacheData, connectAvailable: true)
        XCTAssertEqual(Set(context.keys), [WatchHandoff.readingsKey, WatchHandoff.connectAvailableKey])
        XCTAssertEqual(context[WatchHandoff.connectAvailableKey] as? Bool, true)
        let contextValues = context.values.map { value -> String in
            if let data = value as? Data { return String(decoding: data, as: UTF8.self) }
            return String(describing: value)
        }
        let payloads = [try envelope.encoded(), try history.encoded(), cacheData, try RelayEnvelope.encoder.encode(AlertPreferences())]
            .map { String(decoding: $0, as: UTF8.self) } + events + contextValues
        for payload in payloads {
            XCTAssertFalse(payload.contains(accessMarker), "No access token")
            XCTAssertFalse(payload.contains(refreshMarker), "No refresh token")
            XCTAssertFalse(payload.contains("SESSION"), "No part of either")
            XCTAssertFalse(payload.contains("public-test-client"), "No client id")
            XCTAssertFalse(payload.localizedCaseInsensitiveContains("bearer"))
        }
        XCTAssertTrue(payloads[2].contains("thisPhone"), "The origin is the only addition to the cache")
    }
}

final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
