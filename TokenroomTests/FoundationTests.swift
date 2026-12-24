import XCTest
@testable import Tokenroom

final class FoundationTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach(TestDefaults.remove)
        for folder in folders {
            try? FileManager.default.removeItem(at: folder)
        }
        suites = []
        folders = []
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        return defaults
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func snapshot(_ provider: Provider, used: Double = 40, fetchedAt: Date = .now, resetsAt: Date? = nil) -> QuotaSnapshot {
        QuotaSnapshot(
            provider: provider,
            usedPercent: used,
            resetsAt: resetsAt ?? fetchedAt.addingTimeInterval(86_400),
            fetchedAt: fetchedAt,
            primaryTitle: "Weekly",
            windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)]
        )
    }

    func testDisabledGrokBotStaysDisabledAcrossLaunches() {
        let defaults = makeDefaults()
        defaults.set(["claude", "cursor", "grok", "openai"], forKey: "enabledProviders")

        let first = AppSettings(defaults: defaults)
        XCTAssertFalse(first.isEnabled(.grokBot))
        XCTAssertTrue(first.isEnabled(.claude))

        let relaunched = AppSettings(defaults: defaults)
        XCTAssertFalse(relaunched.isEnabled(.grokBot))
        XCTAssertEqual(defaults.integer(forKey: "settingsVersion"), 2)
    }

    func testEmptySavedListStaysEmpty() {
        let defaults = makeDefaults()
        defaults.set([String](), forKey: "enabledProviders")
        XCTAssertTrue(AppSettings(defaults: defaults).enabled.isEmpty)
        XCTAssertTrue(AppSettings(defaults: defaults).enabled.isEmpty)
    }

    func testFreshInstallEnablesDefaultProviders() {
        let settings = AppSettings(defaults: makeDefaults())
        XCTAssertEqual(settings.enabled, Provider.legacy)
    }

    func testProviderUnknownToSavedSettingsGetsDefaultRule() {
        let defaults = makeDefaults()
        defaults.set(2, forKey: "settingsVersion")
        defaults.set(["claude"], forKey: "enabledProviders")
        defaults.set(["claude", "grok", "grokBot", "openai"], forKey: "knownProviders")
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.isEnabled(.cursor), "Cursor was never seen, and legacy providers start enabled")
        XCTAssertFalse(settings.isEnabled(.grok), "Known and saved as off")
    }

    func testChoicesForProvidersFromANewerVersionAreKept() {
        let defaults = makeDefaults()
        defaults.set(2, forKey: "settingsVersion")
        defaults.set(["claude", "futureBot"], forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue) + ["futureBot"], forKey: "knownProviders")
        defaults.set(["futureBot"], forKey: "menuBarHidden")
        defaults.set(["futureBot": 20.0, "deepseek": 10.0], forKey: "budgets")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.enabled, [.claude])
        settings.setEnabled(.cursor, true)
        settings.setBudget(nil, for: .deepseek)
        XCTAssertEqual(defaults.array(forKey: "enabledProviders") as? [String], ["claude", "cursor", "futureBot"], "Going back to the newer version finds its provider still on")
        XCTAssertTrue((defaults.array(forKey: "knownProviders") as? [String] ?? []).contains("futureBot"), "…and known, so it isn't treated as new")
        XCTAssertEqual(defaults.array(forKey: "menuBarHidden") as? [String], ["futureBot"])
        XCTAssertEqual(defaults.dictionary(forKey: "budgets") as? [String: Double], ["futureBot": 20.0])
    }

    func testProcessOutputLargerThanPipeBufferDoesNotDeadlock() {
        let output = BlockingIO.runProcess(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "head -c 300000 /dev/zero | tr '\\000' a"],
            timeout: 10
        )
        XCTAssertTrue(output.succeeded)
        XCTAssertEqual(output.stdout.count, 300_000)
    }

    func testProcessOutputIsReadWhileEveryBackgroundThreadIsBusy() {
        let busy = 256
        let release = DispatchSemaphore(value: 0)
        for _ in 0..<busy { DispatchQueue.global(qos: .utility).async { release.wait() } }
        defer { for _ in 0..<busy { release.signal() } }
        let output = BlockingIO.runProcess(URL(fileURLWithPath: "/bin/echo"), arguments: ["read"], drainGrace: 0.05)
        XCTAssertTrue(output.succeeded)
        XCTAssertEqual(String(decoding: output.stdout, as: UTF8.self), "read\n")
    }

    func testProcessOutputSurvivesAChildThatKeepsStdoutOpen() throws {
        let pidFile = try makeFolder().appendingPathComponent("child.pid")
        defer {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
        }
        let start = Date()
        let output = BlockingIO.runProcess(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", #"echo '{"version":"1.2.3"}'; sleep 2 & echo $! > "$1""#, "sh", pidFile.path],
            timeout: 5,
            terminateGrace: 0.05,
            drainGrace: 0.05
        )
        XCTAssertTrue(output.succeeded)
        XCTAssertEqual(String(decoding: output.stdout, as: UTF8.self), "{\"version\":\"1.2.3\"}\n")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testProcessIsKilledAfterTimeout() {
        let start = Date()
        let output = BlockingIO.runProcess(
            URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["10"],
            timeout: 0.05,
            terminateGrace: 0.05,
            drainGrace: 0.05
        )
        XCTAssertTrue(output.timedOut)
        XCTAssertFalse(output.succeeded)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testBlockingRunReturnsValue() async throws {
        let value = await BlockingIO.run { 21 * 2 }
        XCTAssertEqual(value, 42)
        let thrown = try await BlockingIO.run { () throws -> Int in 21 * 2 }
        XCTAssertEqual(thrown, 42, "The throwing overload too")
    }

    func testStatusMapping() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(TokenroomHTTP.mapStatus(200, provider: .claude))
        XCTAssertEqual(TokenroomHTTP.mapStatus(401, provider: .claude), .expired(Provider.claude.expiredHint))
        XCTAssertEqual(TokenroomHTTP.mapStatus(403, provider: .cursor), .expired(Provider.cursor.expiredHint))
        XCTAssertEqual(
            TokenroomHTTP.mapStatus(429, retryAfter: "120", provider: .claude, now: now),
            .rateLimited(until: now.addingTimeInterval(120))
        )
        XCTAssertEqual(TokenroomHTTP.mapStatus(429, provider: .claude, now: now), .rateLimited(until: nil))
        XCTAssertEqual(TokenroomHTTP.mapStatus(503, provider: .openai), .unreachable)
    }

    func testRetryAfterHTTPDate() {
        let date = TokenroomHTTP.retryDate("Wed, 21 Oct 2015 07:28:00 GMT")
        XCTAssertEqual(date, Date(timeIntervalSince1970: 1_445_412_480))
        XCTAssertNil(TokenroomHTTP.retryDate("soon"))
    }

    func testRetryIsClampedBetweenAMinuteAndSixHours() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(ProviderStatus.clampedRetry(nil, now: now), now.addingTimeInterval(15 * 60))
        XCTAssertEqual(ProviderStatus.clampedRetry(now.addingTimeInterval(5), now: now), now.addingTimeInterval(60))
        XCTAssertEqual(ProviderStatus.clampedRetry(now.addingTimeInterval(36_000), now: now), now.addingTimeInterval(6 * 3600))
    }

    func testAReadingIsKeptOnlyWhileNothingButItsTimeChanges() {
        let earlier = snapshot(.openai, fetchedAt: Date(timeIntervalSince1970: 1_000), resetsAt: Date(timeIntervalSince1970: 90_000))
        var later = earlier
        later.fetchedAt = Date(timeIntervalSince1970: 2_000)
        XCTAssertTrue(QuotaStore.usageEqual(earlier, later), "Checking again isn't a change")
        var banked = later
        banked.banked = BankedResets(available: 1, expiries: [Date(timeIntervalSince1970: 500_000)])
        XCTAssertFalse(QuotaStore.usageEqual(earlier, banked), "A newly banked reset is")
        var credits = later
        credits.extra = ExtraUsage(title: "Credits", amount: QuotaAmount(remaining: 18.4, unit: "usd"))
        XCTAssertFalse(QuotaStore.usageEqual(earlier, credits), "So are credits or extra usage")
        var bridged = later
        bridged.source = "bridge"
        XCTAssertTrue(QuotaStore.usageEqual(earlier, bridged), "The same values from another source aren't, so sources don't take turns")
    }

    func testCacheKeepsGoodEntriesWhenOthersAreBad() throws {
        let good = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot(.claude)))
        let payload: [String: Any] = [
            "claude": good,
            "cursor": ["bogus": true],
            "someFutureProvider": good,
        ]
        let decoded = SnapshotCache.decode(try JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(Array(decoded.keys), [.claude])
    }

    func testUnknownWindowKindReadsAsPool() throws {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot(.openai))) as! [String: Any]
        var window = (object["windows"] as! [[String: Any]])[0]
        window["kind"] = "someFutureKind"
        object["windows"] = [window]
        let data = try JSONSerialization.data(withJSONObject: ["openai": object])
        XCTAssertEqual(SnapshotCache.decode(data)[.openai]?.windows.first?.kind, .pool)
    }

    func testLegacyGrokBotPlanWindowBecomesLabel() throws {
        var legacy = snapshot(.grokBot)
        legacy.windows.append(QuotaWindow(id: "plan", kind: .pool, title: "SuperGrok Heavy", usedPercent: 40, resetsAt: nil))
        let data = try JSONEncoder().encode(["grokBot": legacy])
        let migrated = try XCTUnwrap(SnapshotCache.decode(data)[.grokBot])
        XCTAssertEqual(migrated.planLabel, "SuperGrok Heavy")
        XCTAssertEqual(migrated.windows.map(\.id), ["weekly"])
    }

    func testCacheRoundTrip() throws {
        let cache = SnapshotCache(directory: try makeFolder())
        let saved = [Provider.claude: snapshot(.claude), .cursor: snapshot(.cursor, used: 12)]
        cache.save(saved)
        XCTAssertEqual(cache.load(), saved)
    }

    func testSnapshotCacheAndRelayEnvelopeDropOnlyBadProviderValues() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let good = snapshot(.claude, used: 30, fetchedAt: now)
        let badBalance = QuotaSnapshot(
            provider: .deepseek,
            usedPercent: 0,
            resetsAt: nil,
            fetchedAt: now,
            primaryTitle: "Balance",
            windows: [
                QuotaWindow(
                    id: "balance-usd",
                    kind: .pool,
                    title: "Balance",
                    usedPercent: 0,
                    resetsAt: nil,
                    amount: QuotaAmount(remaining: .nan, unit: "usd"),
                    metered: false
                ),
            ]
        )
        let badPercent = QuotaSnapshot(
            provider: .cursor,
            usedPercent: .infinity,
            resetsAt: Date(timeIntervalSince1970: .infinity),
            fetchedAt: now,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(
                    id: "weekly",
                    kind: .weekly,
                    title: "Weekly",
                    usedPercent: .nan,
                    resetsAt: Date(timeIntervalSince1970: .infinity)
                ),
            ]
        )

        let cache = SnapshotCache(directory: try makeFolder())
        cache.save([.claude: good, .deepseek: badBalance, .cursor: badPercent])
        XCTAssertEqual(cache.load(), [.claude: good])

        let envelope = RelayEnvelope(
            producer: "mac",
            appVersion: "test",
            checkedAt: now,
            providers: [
                RelayProvider(provider: .claude, status: .live(good), checkedAt: now),
                RelayProvider(provider: .deepseek, status: .live(badBalance), checkedAt: now),
                RelayProvider(provider: .cursor, status: .live(badPercent), checkedAt: now),
            ]
        )
        _ = envelope.materialHash
        let encoded = try envelope.encoded()
        let decoded = try RelayEnvelope.decode(encoded)
        XCTAssertEqual(decoded.providers.map(\.id), ["claude"])

        let readingURL = try makeFolder().appendingPathComponent("readings.json")
        let readingCache = ReadingCache(
            savedAt: now,
            isSample: false,
            items: [
                ReadingCache.Item(provider: RelayProvider(provider: .claude, status: .live(good), checkedAt: now), source: "Mac"),
                ReadingCache.Item(provider: RelayProvider(provider: .deepseek, status: .live(badBalance), checkedAt: now), source: "Mac"),
            ],
            localSource: ReadingCache.SourceSnapshot(RelayMerge.Source(id: "phone", label: "Phone", envelope: envelope, kind: .thisPhone))
        )
        try readingCache.save(to: readingURL)
        let loaded = try XCTUnwrap(ReadingCache.load(from: readingURL))
        XCTAssertEqual(loaded.items.map(\.id), ["claude"])
        XCTAssertEqual(loaded.localSource?.envelope.providers.map(\.id), ["claude"])
    }

    func testMigrationImportsHeadroomSettingsAndCacheOnce() throws {
        let defaults = makeDefaults()
        let legacy = makeDefaults()
        legacy.set(["claude", "openai"], forKey: "enabledProviders")
        legacy.set(15, forKey: "refreshMinutes")
        legacy.set("percents", forKey: "menuStyle")

        let support = try makeFolder()
        let legacyFolder = support.appendingPathComponent("Headroom", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: legacyFolder.appendingPathComponent("snapshots.json"))

        LegacyMigration.runIfNeeded(defaults: defaults, legacyDefaults: legacy, supportDirectory: support)
        XCTAssertEqual(defaults.array(forKey: "enabledProviders") as? [String], ["claude", "openai"])
        XCTAssertEqual(defaults.integer(forKey: "refreshMinutes"), 15)
        XCTAssertEqual(defaults.string(forKey: "menuStyle"), "percents")
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.appendingPathComponent("Tokenroom/snapshots.json").path))

        defaults.set(30, forKey: "refreshMinutes")
        LegacyMigration.runIfNeeded(defaults: defaults, legacyDefaults: legacy, supportDirectory: support)
        XCTAssertEqual(defaults.integer(forKey: "refreshMinutes"), 30, "Runs once; never overwrites later changes")
    }

    func testMigrationLeavesExistingTokenroomSettingsAlone() throws {
        let defaults = makeDefaults()
        defaults.set(["cursor"], forKey: "enabledProviders")
        let legacy = makeDefaults()
        legacy.set(["claude"], forKey: "enabledProviders")
        LegacyMigration.runIfNeeded(defaults: defaults, legacyDefaults: legacy, supportDirectory: try makeFolder())
        XCTAssertEqual(defaults.array(forKey: "enabledProviders") as? [String], ["cursor"])
    }

    func testExpiredGrokAccessIsNotUsedWithoutRefresh() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let live = CredentialReaders.GrokAuth(accessToken: "tok", expiresAt: now.addingTimeInterval(3600), userID: nil)
        XCTAssertEqual(try CredentialReaders.usableGrokToken(live, now: now), "tok")
        let noExpiry = CredentialReaders.GrokAuth(accessToken: "tok", expiresAt: nil, userID: nil)
        XCTAssertEqual(try CredentialReaders.usableGrokToken(noExpiry, now: now), "tok")
        let expired = CredentialReaders.GrokAuth(accessToken: "tok", expiresAt: now.addingTimeInterval(-5), userID: nil)
        XCTAssertThrowsError(try CredentialReaders.usableGrokToken(expired, now: now)) { error in
            XCTAssertEqual(error as? ProviderError, .expired(Provider.grok.expiredHint))
        }
    }

    func testClaudeUserAgentFollowsInstalledCLI() {
        let cli = URL(fileURLWithPath: "/nonexistent/.local/share/claude/versions/2.1.280")
        XCTAssertEqual(CredentialReaders.claudeUserAgent(forCLI: cli), "claude-cli/2.1.280 (external, cli)")
        let desktop = URL(fileURLWithPath: "/nonexistent/claude-code/2.1.281/claude.app/Contents/MacOS/claude")
        XCTAssertEqual(CredentialReaders.claudeVersion(of: desktop), "2.1.281")
        XCTAssertNil(CredentialReaders.claudeVersion(of: URL(fileURLWithPath: "/nonexistent/bin/claude")))
        XCTAssertEqual(CredentialReaders.claudeUserAgent(forCLI: nil), "claude-cli (external, cli)")
    }

    @MainActor
    func testExpiredSessionKeepsLastReadingFaded() async throws {
        let client = ScriptedClient(provider: .cursor, results: [
            .success(snapshot(.cursor, used: 63)),
            .failure(.expired(Provider.cursor.expiredHint)),
        ])
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        await store.refresh(force: true)

        guard case .expired(_, let cached?) = store.statuses[.cursor] else {
            return XCTFail("Expected an expired status with the last reading, got \(String(describing: store.statuses[.cursor]))")
        }
        XCTAssertEqual(cached.usedPercent, 63)
        let meter = try XCTUnwrap(store.menuMeters.first { $0.provider == .cursor })
        XCTAssertTrue(meter.isStale)
        XCTAssertEqual(meter.valueText, "63")
    }

    @MainActor
    func testClaudeIsNotAskedTwiceWithinItsMinimumInterval() async throws {
        let client = ScriptedClient(provider: .claude, results: [.success(snapshot(.claude))])
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1, "Claude's usage endpoint allows about one call every few minutes")
    }

    @MainActor
    func testARestingReadThatHangsStillFinishesTheCheck() async throws {
        let client = HungBetweenClient(snapshot: snapshot(.claude))
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        let started = Date()
        await store.refresh(force: true)
        XCTAssertFalse(store.isRefreshing)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(store.statuses[.claude]?.snapshot?.usedPercent, 40)
    }

    func testKeychainWorkRunsOneAtATime() {
        let counts = OverlapCounts()
        let finished = expectation(description: "background keychain calls finished")
        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                KeychainGate.sync {
                    counts.enter()
                    Thread.sleep(forTimeInterval: 0.002)
                    counts.leave()
                }
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 15)
        XCTAssertEqual(counts.peak, 1)
    }

    func testKeychainWorkCanReenter() {
        let value = DispatchQueue.global(qos: .utility).sync {
            KeychainGate.sync { KeychainGate.sync { 7 } }
        }
        XCTAssertEqual(value, 7)
    }

    @MainActor
    func testRateLimitedProviderWaitsForRetryAfter() async throws {
        let client = ScriptedClient(provider: .claude, results: [
            .failure(.rateLimited(until: Date().addingTimeInterval(600))),
            .success(snapshot(.claude)),
        ])
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        guard case .rateLimited = store.statuses[.claude] else {
            return XCTFail("Expected rate limited, got \(String(describing: store.statuses[.claude]))")
        }
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1, "No call before Retry-After")
    }

    @MainActor
    func testUnchangedUsageStillUpdatesCheckedAt() async throws {
        let first = Date(timeIntervalSince1970: 1_000)
        let second = Date(timeIntervalSince1970: 2_000)
        let reset = Date(timeIntervalSince1970: 90_000)
        let client = ScriptedClient(provider: .cursor, results: [
            .success(snapshot(.cursor, fetchedAt: first, resetsAt: reset)),
            .success(snapshot(.cursor, fetchedAt: second, resetsAt: reset)),
        ])
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 2)
        XCTAssertEqual(store.checkedAt[.cursor], second)
        XCTAssertEqual(store.statuses[.cursor]?.snapshot?.fetchedAt, first, "Same usage keeps the first reading")
    }

    @MainActor
    func testAFailedCallStillCountsTowardClaudesSpacing() async throws {
        let client = ScriptedClient(provider: .claude, results: [
            .failure(.unreachable),
            .success(snapshot(.claude)),
        ])
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1, "Spacing counts from the last call, so an outage doesn't bring the next one closer")
    }

    @MainActor
    func testAMissingLoginDoesNotSpaceOutTheNextCheck() async throws {
        let client = ScriptedClient(provider: .claude, results: [
            .failure(.signedOut(Provider.claude.signInHint)),
            .success(snapshot(.claude)),
        ])
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 2, "Nothing was called without a login: signing in is met with a check")
        guard case .live = store.statuses[.claude] else {
            return XCTFail("Expected live, got \(String(describing: store.statuses[.claude]))")
        }

        let refused = ScriptedClient(provider: .claude, results: [.failure(.expired(Provider.claude.expiredHint)), .success(snapshot(.claude))])
        let other = QuotaStore(settings: AppSettings(defaults: makeDefaults()), clients: [refused], cache: SnapshotCache(directory: try makeFolder()))
        await other.refresh(force: true)
        await other.refresh(force: true)
        XCTAssertEqual(refused.calls, 1)
    }

    @MainActor
    func testChecksThatAllFailedToConnectDontSpaceOutTheNext() async throws {
        let defaults = makeDefaults()
        defaults.set(["claude", "antigravity"], forKey: "enabledProviders")
        StubURLProtocol.reset()
        StubURLProtocol.failure = URLError(.notConnectedToInternet)
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }
        let claude = ReachingClient(provider: .claude, reading: snapshot(.claude))
        let agy = ReachingClient(provider: .antigravity, reading: snapshot(.antigravity))
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [claude, agy], cache: SnapshotCache(directory: try makeFolder()))
        let gate = TestGate()
        store.waitBeforeOfflineRetry = { await gate.wait() }
        defer { gate.open(); store.stop() }
        await store.refresh(force: true)
        StubURLProtocol.failure = nil
        await store.refresh(force: true)
        XCTAssertEqual(claude.calls, 2, "Nothing reached the network: the Mac was offline, so no call counts")
        XCTAssertEqual(agy.calls, 2)
    }

    @MainActor
    func testSigningInIsCheckedAtOnce() async throws {
        let client = ScriptedClient(provider: .claude, results: [
            .failure(.unreachable),
            .success(snapshot(.claude)),
        ])
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        await store.credentialsChanged(for: .claude)
        XCTAssertEqual(client.calls, 2, "New credentials aren't held to the old ones' spacing")
        XCTAssertEqual(client.credentialChanges, 1, "The client forgets what it kept from the old login")
    }

    func testSigningInClearsClaudesOwnWait() {
        let now = Date()
        let client = ClaudeClient()
        client.state.recordDirect(snapshot(.claude, fetchedAt: now))
        client.state.block(until: now.addingTimeInterval(3600))
        client.credentialsChanged()
        XCTAssertNil(client.state.blockedUntil, "Claude's Retry-After came from the old login")
        XCTAssertNil(client.state.lastDirect, "So did its last direct read")
    }

    @MainActor
    func testARateLimitedProviderStillTakesLocalReadings() async throws {
        let local = snapshot(.claude, used: 55)
        let client = ScriptedClient(provider: .claude, results: [.failure(.rateLimited(until: Date().addingTimeInterval(3600)))], between: local)
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1, "No call before Retry-After")
        XCTAssertEqual(client.betweenCalls.count, 1, "Claude's status line still counts meanwhile")
        XCTAssertEqual(store.statuses[.claude]?.snapshot?.usedPercent, 55)
    }

    @MainActor
    func testForcedRefreshesDuringACheckShareOneMore() async throws {
        let client = GatedClient(provider: .cursor)
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        let first = Task { await store.refresh(force: true) }
        for _ in 0..<1000 where client.calls == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(client.calls, 1, "The first check reached the client")
        let waiting = (0..<3).map { _ in Task { await store.refresh(force: true) } }
        for _ in 0..<20 {
            await Task.yield()
        }
        client.release()
        await first.value
        for task in waiting {
            await task.value
        }
        XCTAssertEqual(client.calls, 2, "Three refreshes asked for during a check share one more, not three overlapping ones")
    }

    func testTheSameResetWithinAMinuteIsNoChange() {
        let reset = Date(timeIntervalSince1970: 1_790_400_000.123_456)
        var direct = snapshot(.claude, used: 40, resetsAt: reset)
        direct.windows[0].resetsAt = reset
        var bridge = direct
        bridge.resetsAt = reset.addingTimeInterval(-0.123_456)
        bridge.windows[0].resetsAt = reset.addingTimeInterval(-0.123_456)
        bridge.source = "bridge"
        XCTAssertTrue(QuotaStore.usageEqual(direct, bridge), "Microseconds from one source, whole seconds from the other")
        bridge.windows[0].resetsAt = reset.addingTimeInterval(3600)
        XCTAssertFalse(QuotaStore.usageEqual(direct, bridge))
    }

    @MainActor
    func testARestingProviderStillTakesACheapLocalReading() async throws {
        let now = Date()
        let direct = snapshot(.claude, used: 40, fetchedAt: now.addingTimeInterval(-60))
        let local = snapshot(.claude, used: 55, fetchedAt: now)
        let client = ScriptedClient(provider: .claude, results: [.success(direct)], between: local)
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [client],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        XCTAssertEqual(client.betweenCalls, [], "Due providers are called directly")
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1, "Claude's endpoint rests between calls")
        XCTAssertEqual(client.betweenCalls, [direct], "The local reading builds on the last one")
        XCTAssertEqual(store.statuses[.claude]?.snapshot?.usedPercent, 55)
        XCTAssertEqual(store.checkedAt[.claude], now)
    }

    @MainActor
    func testCheckTimesSurviveARelaunch() async throws {
        let folder = try makeFolder()
        let defaults = makeDefaults()
        let fetchedAt = Date(timeIntervalSince1970: 1_790_000_000)
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [ScriptedClient(provider: .cursor, results: [.success(snapshot(.cursor, fetchedAt: fetchedAt))])],
            cache: SnapshotCache(directory: folder)
        )
        await store.refresh(force: true)
        let relaunched = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: folder))
        XCTAssertEqual(relaunched.checkedAt[.cursor], fetchedAt)
        XCTAssertEqual(relaunched.lastChecked(.cursor), fetchedAt)
    }

    @MainActor
    func testRelayedWindowsCarryTheMacsPaceAndCategory() async throws {
        let now = Date()
        let reset = now.addingTimeInterval(3.5 * 86_400)
        let reading = QuotaSnapshot(
            provider: .claude, usedPercent: 70, resetsAt: reset, fetchedAt: now, primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 70, resetsAt: reset, windowSeconds: 7 * 86_400),
                QuotaWindow(id: "credits", kind: .pool, title: "Credits", usedPercent: 0, resetsAt: nil, amount: QuotaAmount(remaining: 5, unit: "usd"), metered: false),
            ]
        )
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults()),
            clients: [ScriptedClient(provider: .claude, results: [.success(reading)])],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        let relayed = try XCTUnwrap(store.relayEnvelope(at: now).providers.first { $0.id == "claude" })
        XCTAssertEqual(relayed.category, "subscription")
        let weekly = try XCTUnwrap(relayed.windows.first { $0.id == "weekly" })
        let runsOut = try XCTUnwrap(weekly.pace?.runsOutAt)
        XCTAssertEqual(runsOut.timeIntervalSince(now), 1.5 * 86_400, accuracy: 60)
        XCTAssertNil(relayed.windows.first { $0.id == "credits" }?.pace, "A balance has no pace")
        XCTAssertEqual(store.windowPaces(for: .claude, now: now)["weekly"]?.verdict, .ahead)
        XCTAssertNil(store.windowPaces(for: .claude, now: now)["credits"])

        let weeks = store.weeks(for: .claude)
        XCTAssertEqual(Set(weeks.keys), ["weekly", "credits"], "Keyed by window, without the provider")
        XCTAssertEqual(weeks["credits"]?.amountPoints.map(\.remaining), [5], "Dollar balances keep their amount")
        XCTAssertEqual(weeks["weekly"]?.points.map(\.used), [70])
        XCTAssertNil(weeks["weekly"]?.amounts)
    }

    @MainActor
    func testNewsIsOnlyFetchedOnceTurnedOn() async throws {
        StubURLProtocol.reset()
        StubURLProtocol.handler = { _ in (404, Data()) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }
        let defaults = makeDefaults()
        let news = NewsStore(defaults: defaults, directory: try makeFolder(), fetch: { await NewsFetcher.refresh($0.cache, sources: $0.sources, following: $0.vendors, maxAge: $0.maxAge, now: $0.now, forcedSources: $0.forcedSources, isAllowed: $0.isAllowed) }, notify: { _, _, _ in })
        news.followedSources = []
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [],
            cache: SnapshotCache(directory: try makeFolder()),
            news: news
        )
        await store.refreshNews(force: true)
        XCTAssertTrue(StubURLProtocol.requests.isEmpty, "News is opt-in: nothing goes out")

        store.settings.newsEnabled = true
        await store.refreshNews(force: true)
        XCTAssertEqual(StubURLProtocol.requests.map { $0.url?.host }, ["openrouter.ai"], "OpenRouter's public model list, with no key")
        XCTAssertNil(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"))
    }

    @MainActor
    func testBudgetCurrencyFollowsTheBalance() async throws {
        let defaults = makeDefaults()
        defaults.set(["moonshot", "deepseek"], forKey: "enabledProviders")
        let china = try MoonshotParser.snapshot(from: Data(#"{"data":{"available_balance":80}}"#.utf8), region: "China")
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [ScriptedClient(provider: .moonshot, results: [.success(china)])],
            cache: SnapshotCache(directory: try makeFolder())
        )
        XCTAssertEqual(store.budgetUnit(for: .moonshot), "usd", "Dollars until a reading says otherwise")
        await store.refresh(force: true)
        XCTAssertEqual(store.budgetUnit(for: .moonshot), "cny")
        XCTAssertEqual(store.budgetUnit(for: .deepseek), "usd")
    }

    @MainActor
    func testBankedResetsAddUpAcrossConnectedProviders() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai", "claude", "cursor"], forKey: "enabledProviders")
        var codex = snapshot(.openai)
        codex.banked = BankedResets(available: 2)
        var claude = snapshot(.claude)
        claude.banked = BankedResets(available: 0)
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [
                ScriptedClient(provider: .openai, results: [.success(codex)]),
                ScriptedClient(provider: .claude, results: [.success(claude)]),
                ScriptedClient(provider: .cursor, results: [.failure(.signedOut(Provider.cursor.signInHint))]),
            ],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        XCTAssertEqual(store.bankedResets.count, 2)
        XCTAssertEqual(store.bankedResets.providers, [.openai])
    }

    @MainActor
    func testBankedResetsCountedFromAGivenListMatchTheStoresOwn() throws {
        let defaults = makeDefaults()
        defaults.set(["openai", "claude", "cursor", "grok"], forKey: "enabledProviders")
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: try makeFolder()))
        var codex = snapshot(.openai, used: 20)
        codex.banked = BankedResets(available: 2)
        var claude = snapshot(.claude, used: 80)
        claude.banked = BankedResets(available: 1)
        var grok = snapshot(.grok, used: 50)
        grok.banked = BankedResets(available: 0)
        store.statuses = [
            .openai: .live(codex), .claude: .live(claude), .grok: .live(grok),
            .cursor: .signedOut(Provider.cursor.signInHint),
        ]
        let connected = store.connectedProviders
        XCTAssertEqual(connected, [.claude, .grok, .openai], "Most used first")
        let counted = store.bankedResets(among: connected)
        XCTAssertEqual(counted.count, store.bankedResets.count)
        XCTAssertEqual(counted.providers, store.bankedResets.providers)
        XCTAssertEqual(counted.count, 3)
        XCTAssertEqual(counted.providers, [.claude, .openai], "The pill opens the first provider in the popover's order")
        XCTAssertEqual(store.bankedResets(among: [.openai, .claude]).providers, [.openai, .claude], "The order is the list's, not the store's")
        XCTAssertEqual(store.bankedResets(among: []).count, 0, "A provider's detail and an empty popover count nothing")
        XCTAssertEqual(store.bankedResets(among: []).providers, [])
    }

    func testABankedResetPastItsExpiryIsNoLongerCounted() {
        let measured = Date(timeIntervalSince1970: 1_790_000_000)
        let noon = measured.addingTimeInterval(3 * 3600)
        let later = measured.addingTimeInterval(86_400)
        let one = BankedResets(available: 1, expiries: [noon])
        XCTAssertEqual(one.current(at: measured, measuredAt: measured), one)
        XCTAssertNil(one.current(at: noon, measuredAt: measured), "Gone once its expiry passes")

        let mixed = BankedResets(available: 3, expiries: [noon, later])
        XCTAssertEqual(mixed.current(at: noon.addingTimeInterval(60), measuredAt: measured), BankedResets(available: 2, expiries: [later]), "One with an unknown expiry stays")
        XCTAssertEqual(ReadingText.banked(mixed.current(at: noon.addingTimeInterval(60), measuredAt: measured)!, now: noon.addingTimeInterval(60)).hasPrefix("2 banked resets"), true)
        XCTAssertNil(BankedResets(available: 1, expiries: [noon, later]).current(at: later, measuredAt: measured), "Never below 0")
        XCTAssertEqual(BankedResets(available: 1, expiries: [noon]).current(at: later, measuredAt: noon.addingTimeInterval(60))?.available, 1, "An expiry the count already left out isn't taken off again")
        XCTAssertEqual(BankedResets(available: 2).current(at: later, measuredAt: measured)?.available, 2)

        var reading = QuotaSnapshot(provider: .openai, usedPercent: 10, resetsAt: nil, fetchedAt: measured, primaryTitle: "Weekly", windows: [])
        reading.banked = one
        XCTAssertEqual(reading.availableBanked(at: measured)?.available, 1)
        XCTAssertNil(reading.availableBanked(at: noon))
        let relayed = RelayProvider(provider: .openai, status: .live(reading), checkedAt: measured)
        XCTAssertEqual(relayed.availableBanked(at: measured)?.available, 1)
        XCTAssertNil(relayed.availableBanked(at: noon), "The iPhone and Watch count it the same way")
    }

    @MainActor
    func testTheBankedPillDropsAResetOnceItExpires() async throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        var codex = snapshot(.openai)
        codex.banked = BankedResets(available: 1, expiries: [codex.fetchedAt.addingTimeInterval(3600)])
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [ScriptedClient(provider: .openai, results: [.success(codex)])],
            cache: SnapshotCache(directory: try makeFolder())
        )
        await store.refresh(force: true)
        store.ageReadings(at: codex.fetchedAt.addingTimeInterval(60))
        XCTAssertEqual(store.bankedResets.count, 1)
        store.ageReadings(at: codex.fetchedAt.addingTimeInterval(3600))
        XCTAssertEqual(store.bankedResets.count, 0)
        XCTAssertEqual(store.bankedResets.providers, [])
    }

    @MainActor
    func testAlertChoicesMadeOnTheMacAreStampedAndKept() throws {
        let defaults = makeDefaults()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: try makeFolder()))
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        store.updateAlertPreferences({ $0.lowBalance = false }, now: now)
        XCTAssertFalse(store.settings.alertPreferences.lowBalance)
        XCTAssertEqual(store.settings.alertPreferences.updatedAt, now, "Stamped so the newer copy wins in iCloud")
        XCTAssertEqual(AppSettings(defaults: defaults).alertPreferences, store.settings.alertPreferences, "Saved")

        store.updateAlertPreferences({ $0.lowBalance = false }, now: now.addingTimeInterval(60))
        XCTAssertEqual(store.settings.alertPreferences.updatedAt, now, "No change, no new stamp")
    }

    @MainActor
    func testWithoutICloudTheMacsOwnAlertChoicesApply() async throws {
        let settings = AppSettings(defaults: makeDefaults())
        settings.alertPreferences.thresholds = [95]
        let store = QuotaStore(settings: settings, clients: [], cache: SnapshotCache(directory: try makeFolder()))
        let preferences = await store.currentAlertPreferences()
        XCTAssertEqual(preferences.thresholds, [95])
    }

    func testOrganizationKeysNeverTurnOnByThemselves() {
        let settings = AppSettings(defaults: makeDefaults(), detectsSession: { _ in true })
        for provider in Provider.allCases {
            XCTAssertEqual(settings.isEnabled(provider), provider.category != .orgSpend, "\(provider)")
        }
    }

    func testDetectionOnlyTurnsOnProvidersNewToThisInstall() {
        let defaults = makeDefaults()
        let unseen: [Provider] = [.copilot, .devin, .xaiOrg]
        defaults.set(2, forKey: "settingsVersion")
        defaults.set(["claude"], forKey: "enabledProviders")
        defaults.set(Provider.allCases.filter { !unseen.contains($0) }.map(\.rawValue), forKey: "knownProviders")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.newlyKnown, unseen)
        XCTAssertEqual(settings.enabled, [.claude], "Nothing turns on before detection")

        settings.enableDetected([.copilot, .xaiOrg, .cursor])
        XCTAssertEqual(settings.enabled, [.claude, .copilot], "Cursor was known and off; xAI is an organization key; Devin wasn't found")
        XCTAssertTrue(settings.newlyKnown.isEmpty)
        settings.enableDetected([.devin])
        XCTAssertFalse(settings.isEnabled(.devin), "Only once per launch")
        XCTAssertTrue(AppSettings(defaults: defaults).newlyKnown.isEmpty, "Now they're known")
    }

    func testNewsAndAlertChoicesPersist() {
        let defaults = makeDefaults()
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.newsEnabled, "News is opt-in")
        settings.newsEnabled = true
        settings.alertPreferences.lowBalance = false
        settings.alertPreferences.touch(now: Date(timeIntervalSince1970: 1_790_000_000), timeZone: TimeZone(identifier: "UTC")!)
        let relaunched = AppSettings(defaults: defaults)
        XCTAssertTrue(relaunched.newsEnabled)
        XCTAssertEqual(relaunched.alertPreferences, settings.alertPreferences)
    }

    func testCheckTimesRoundTripAndSkipUnknownProviders() throws {
        let cache = SnapshotCache(directory: try makeFolder())
        XCTAssertTrue(cache.loadChecked().isEmpty)
        let checked: [Provider: Date] = [.claude: Date(timeIntervalSince1970: 1_790_000_000), .deepseek: Date(timeIntervalSince1970: 1_790_000_600)]
        cache.saveChecked(checked)
        XCTAssertEqual(cache.checkedURL.lastPathComponent, "checked.json")
        XCTAssertEqual(cache.loadChecked(), checked)

        try Data(#"{"claude":812030400,"someFutureProvider":812030400}"#.utf8).write(to: cache.checkedURL)
        XCTAssertEqual(cache.loadChecked(), [.claude: Date(timeIntervalSince1970: 1_790_337_600)])
        try Data("not json".utf8).write(to: cache.checkedURL)
        XCTAssertTrue(cache.loadChecked().isEmpty)
    }

    func testGenerationCacheEnforcesTTLGenerationLRUClockRollbackAndRemoval() {
        let cache = GenerationCache<String, Int>(limit: 2, ttl: 60)
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)

        cache.store(1, for: "a", generation: 1, at: t0)
        cache.store(2, for: "b", generation: 1, at: t0)
        XCTAssertEqual(cache.value(for: "a", generation: 1, now: t0.addingTimeInterval(10)), 1)
        cache.store(3, for: "c", generation: 1, at: t0.addingTimeInterval(15))
        XCTAssertEqual(cache.value(for: "a", generation: 1, now: t0.addingTimeInterval(20)), 1, "Recently read entry stays over older unread entry")
        XCTAssertNil(cache.value(for: "b", generation: 1, now: t0.addingTimeInterval(20)), "Least recently used entry was evicted")
        XCTAssertEqual(cache.value(for: "c", generation: 1, now: t0.addingTimeInterval(20)), 3)

        XCTAssertNil(cache.value(for: "a", generation: 1, now: t0.addingTimeInterval(60)), "Expired at TTL boundary")
        XCTAssertNil(cache.value(for: "c", generation: 2, now: t0.addingTimeInterval(20)), "Generation mismatch drops entry")

        cache.store(4, for: "d", generation: 2, at: t0.addingTimeInterval(100))
        XCTAssertNil(cache.value(for: "d", generation: 2, now: t0.addingTimeInterval(99)), "Clock rollback drops entry")

        cache.store(5, for: "e", generation: 2, at: t0)
        XCTAssertNil(cache.entry(for: "e", generation: 2, now: t0, where: { $0 > 10 }), "Failing predicate removes entry")
        XCTAssertNil(cache.value(for: "e", generation: 2, now: t0))

        cache.store(6, for: "acct:1", generation: 2, at: t0)
        cache.store(7, for: "acct:2", generation: 2, at: t0, removing: { $0.hasPrefix("acct:") && $0 != "acct:2" })
        XCTAssertNil(cache.value(for: "acct:1", generation: 2, now: t0))
        XCTAssertEqual(cache.entry(for: "acct:2", generation: 2, now: t0)?.value, 7)

        cache.removeAll { $0.hasPrefix("acct:") }
        XCTAssertNil(cache.value(for: "acct:2", generation: 2, now: t0))
    }
}

private final class OverlapCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var peak = 0

    func enter() {
        lock.lock()
        current += 1
        peak = max(peak, current)
        lock.unlock()
    }

    func leave() {
        lock.lock()
        current -= 1
        lock.unlock()
    }
}

private final class HungBetweenClient: ProviderClient, @unchecked Sendable {
    let provider: Provider = .claude
    let snapshot: QuotaSnapshot
    var fetchBudget: TimeInterval { 0.25 }

    init(snapshot: QuotaSnapshot) {
        self.snapshot = snapshot
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        .success(snapshot)
    }

    func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot? {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return nil
    }
}

private final class GatedClient: ProviderClient, @unchecked Sendable {
    let provider: Provider
    private let lock = NSLock()
    private var count = 0
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(provider: Provider) {
        self.provider = provider
    }

    var calls: Int {
        lock.withLock { count }
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let waits = lock.withLock { () -> Bool in
            count += 1
            return !isOpen
        }
        if waits {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock { () -> Bool in
                    if isOpen { return true }
                    waiting.append(continuation)
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        }
        let now = Date()
        return .success(QuotaSnapshot(
            provider: provider, usedPercent: 40, resetsAt: now.addingTimeInterval(86_400), fetchedAt: now, primaryTitle: "This cycle",
            windows: [QuotaWindow(id: "cycle", kind: .billingCycle, title: "This cycle", usedPercent: 40, resetsAt: now.addingTimeInterval(86_400))]
        ))
    }

    func release() {
        let continuations = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        continuations.forEach { $0.resume() }
    }
}

private final class ScriptedClient: ProviderClient, @unchecked Sendable {
    let provider: Provider
    private let lock = NSLock()
    private var results: [Result<QuotaSnapshot, ProviderError>]
    private var count = 0
    private let between: QuotaSnapshot?
    private var previousSnapshots: [QuotaSnapshot?] = []

    init(provider: Provider, results: [Result<QuotaSnapshot, ProviderError>], between: QuotaSnapshot? = nil) {
        self.provider = provider
        self.results = results
        self.between = between
    }

    var calls: Int {
        lock.withLock { count }
    }

    var betweenCalls: [QuotaSnapshot?] {
        lock.withLock { previousSnapshots }
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        lock.withLock {
            count += 1
            return results.count > 1 ? results.removeFirst() : results[0]
        }
    }

    func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot? {
        lock.withLock {
            previousSnapshots.append(previous)
            return between
        }
    }

    private var changes = 0

    var credentialChanges: Int {
        lock.withLock { changes }
    }

    func credentialsChanged() {
        lock.withLock { changes += 1 }
    }
}
