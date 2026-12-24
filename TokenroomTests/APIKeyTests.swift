import XCTest
@testable import Tokenroom

final class APIKeyTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []
    private var stores: [APIKeyStore] = []

    override func tearDown() {
        for store in stores {
            for provider in Provider.allCases where provider.readsWithKey {
                try? store.remove(for: provider)
            }
        }
        suites.forEach(TestDefaults.remove)
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        stores = []
        suites = []
        folders = []
        super.tearDown()
    }

    private func fixture(_ name: String) -> Data {
        try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json"))
    }

    private func makeDefaults() -> UserDefaults {
        let suite = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(suite.name)
        return suite.defaults
    }

    private func makeFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        folders.append(folder)
        return folder
    }

    func testOpenRouterKeyLimitIsAMonthlyMeter() throws {
        let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
        let snapshot = try OpenRouterParser.snapshot(from: fixture("openrouter-limited"), fetchedAt: now)
        let window = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(window.kind, .monthly)
        XCTAssertTrue(window.isMetered)
        XCTAssertEqual(window.usedPercent, 25.5, accuracy: 0.001)
        XCTAssertEqual(window.amount?.remaining ?? 0, 74.5, accuracy: 0.001)
        XCTAssertEqual(window.resetsAt, Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 10, day: 1)))
        XCTAssertEqual(window.startsAt, Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 1)))
        XCTAssertNil(snapshot.planLabel)
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(json.contains("masked"), "The key's label is never kept")
    }

    func testOpenRouterWithoutLimitShowsSpendUnmetered() throws {
        let snapshot = try OpenRouterParser.snapshot(from: fixture("openrouter-unlimited"))
        let window = try XCTUnwrap(snapshot.windows.first)
        XCTAssertFalse(window.isMetered)
        XCTAssertEqual(window.amount?.used ?? 0, 61.35, accuracy: 0.001)
        XCTAssertEqual(snapshot.planLabel, "Free tier")
        XCTAssertEqual(ReadingText.amountHeadline(window.amount!)?.hasSuffix("spent"), true)
    }

    func testOpenRouterLimitWithoutWhatsLeftIsNotAFullKey() throws {
        let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
        XCTAssertThrowsError(try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":100,"limit_reset":"monthly","usage":310.2,"usage_monthly":25.5}}"#.utf8), fetchedAt: now),
                             "A capped key without what's left keeps its last reading rather than becoming spend only")
        let spent = try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":100,"limit_remaining":0,"limit_reset":"monthly"}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(spent.usedPercent, 100, accuracy: 0.001, "An explicit 0 left is a spent key")
    }

    func testOpenRouterLifetimeUsageIsNeverThisMonth() throws {
        let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
        let snapshot = try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":null,"usage":310.2}}"#.utf8), fetchedAt: now)
        let window = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(window.id, "usage-total")
        XCTAssertEqual(window.title, "All time")
        XCTAssertNil(window.resetsAt)
        XCTAssertNil(window.startsAt)
        XCTAssertEqual(window.amount?.used ?? 0, 310.2, accuracy: 0.001)
        XCTAssertNil(Forecast.text(for: window, history: nil, checkedAt: now, now: now), "No projected month from a lifetime total")
        XCTAssertThrowsError(try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":null}}"#.utf8), fetchedAt: now)) {
            XCTAssertEqual($0 as? ProviderError, .parse)
        }
    }

    func testOpenRouterPeriodsResetAtUTCMidnight() {
        let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 24, hour: 15))!
        let daily = OpenRouterParser.period("daily", now: now, calendar: .gregorianUTC)
        XCTAssertEqual(daily.end, Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25)))
        let weekly = OpenRouterParser.period("weekly", now: now, calendar: .gregorianUTC)
        XCTAssertEqual(weekly.start, Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 21)), "Weeks start Monday")
        XCTAssertEqual(OpenRouterParser.period(nil, now: now, calendar: .gregorianUTC).kind, .pool)
    }

    func testDeepSeekBalancePerCurrency() throws {
        let snapshot = try DeepSeekParser.snapshot(from: fixture("deepseek-balance"))
        XCTAssertEqual(snapshot.windows.map(\.id), ["balance-usd", "balance-cny"])
        XCTAssertEqual(snapshot.windows.first?.amount?.remaining ?? 0, 12.4, accuracy: 0.001)
        XCTAssertFalse(snapshot.windows.first?.isMetered ?? true)
        XCTAssertEqual(AmountFormat.text(12.4, unit: "usd", locale: Locale(identifier: "en_US")), "$12.40")
    }

    func testMoonshotRegionPicksHostAndCurrency() throws {
        let global = try MoonshotParser.snapshot(from: fixture("moonshot-balance"), region: "Global")
        XCTAssertEqual(global.windows.first?.amount?.unit, "usd")
        XCTAssertEqual(global.windows.first?.amount?.remaining ?? 0, 49.58894, accuracy: 0.0001)
        let china = try MoonshotParser.snapshot(from: fixture("moonshot-balance"), region: "China")
        XCTAssertEqual(china.windows.first?.amount?.unit, "cny")
        XCTAssertEqual(MoonshotEndpoint.balanceURL(region: "China").host, "api.moonshot.cn")
        XCTAssertEqual(MoonshotEndpoint.balanceURL(region: nil).host, "api.moonshot.ai")
    }

    func testVercelCredits() throws {
        let snapshot = try VercelGatewayParser.snapshot(from: fixture("vercel-credits"))
        XCTAssertEqual(snapshot.windows.first?.amount?.remaining ?? 0, 95.5, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows.first?.amount?.used ?? 0, 4.5, accuracy: 0.001)
    }

    func testAPIKeyParsersRejectNonFiniteNumbers() throws {
        for bad in ["NaN", "Infinity", "-Infinity"] {
            XCTAssertThrowsError(try DeepSeekParser.snapshot(from: Data(#"{"balance_infos":[{"currency":"USD","total_balance":"\#(bad)"}]}"#.utf8)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
            XCTAssertThrowsError(try MoonshotParser.snapshot(from: Data(#"{"data":{"available_balance":"\#(bad)"}}"#.utf8), region: nil), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
            XCTAssertThrowsError(try VercelGatewayParser.snapshot(from: Data(#"{"balance":"\#(bad)","total_used":"4.5"}"#.utf8)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
            XCTAssertThrowsError(try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":"\#(bad)","limit_remaining":10}}"#.utf8)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
            XCTAssertThrowsError(try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":null,"usage_monthly":"\#(bad)"}}"#.utf8)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
            XCTAssertThrowsError(try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":null,"usage":"\#(bad)"}}"#.utf8)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
        }
        let vercel = try VercelGatewayParser.snapshot(from: Data(#"{"balance":"10","total_used":"Infinity"}"#.utf8))
        XCTAssertEqual(vercel.windows.first?.amount?.remaining, 10)
        XCTAssertNil(vercel.windows.first?.amount?.used)
        XCTAssertNoThrow(try JSONEncoder().encode(vercel))
    }

    func testKeyStoreRoundTripShowsOnlyTheLastFour() throws {
        let store = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        stores.append(store)
        XCTAssertNil(store.key(for: .openrouter))
        try store.save("  test-key-value-a1b2  ", for: .openrouter)
        XCTAssertEqual(store.key(for: .openrouter), "test-key-value-a1b2", "Pasted whitespace is trimmed")
        XCTAssertEqual(store.metadata(for: .openrouter)?.last4, "a1b2")
        try store.save("second-key-9z9z", for: .openrouter, region: "China")
        XCTAssertEqual(store.key(for: .openrouter), "second-key-9z9z", "Saving again replaces the key")
        XCTAssertEqual(store.metadata(for: .openrouter)?.region, "China")
        try store.remove(for: .openrouter)
        XCTAssertFalse(store.hasKey(for: .openrouter))
        XCTAssertThrowsError(try store.save("   ", for: .deepseek))
    }

    func testAKeysWarningIsKeptWithIt() throws {
        let store = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        stores.append(store)
        try store.save("test-key-value-c3d4", for: .xaiOrg, warning: "This key can also change your team's keys or billing.")
        XCTAssertEqual(store.metadata(for: .xaiOrg)?.warning, "This key can also change your team's keys or billing.")
        try store.save("test-key-value-e5f6", for: .xaiOrg)
        XCTAssertNil(store.metadata(for: .xaiOrg)?.warning, "A new key starts without the old key's warning")

        let older = try JSONDecoder().decode(APIKeyStore.Metadata.self, from: Data(#"{"last4":"a1b2","addedAt":812030400,"region":"China"}"#.utf8))
        XCTAssertNil(older.warning, "Keys saved before warnings existed still read")
        XCTAssertEqual(older.region, "China")
    }

    func testReplacingAKeyStartsFromTheChoiceSavedWithIt() throws {
        let copilot = try XCTUnwrap(Provider.copilot.keySpec)
        XCTAssertEqual(copilot.initialChoice(saved: nil), "Pro", "A new token starts on the first plan")

        let store = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        stores.append(store)
        try store.save("test-token-value-g7h8", for: .copilot, region: "Max")
        XCTAssertEqual(copilot.initialChoice(saved: store.metadata(for: .copilot)), "Max")

        let retired = APIKeyStore.Metadata(last4: "g7h8", addedAt: .now, region: "A plan GitHub dropped")
        XCTAssertEqual(copilot.initialChoice(saved: retired), "Pro", "A choice this version doesn't offer falls back to the first")
        let china = APIKeyStore.Metadata(last4: "c3d4", addedAt: .now, region: "China")
        XCTAssertEqual(try XCTUnwrap(Provider.moonshot.keySpec).initialChoice(saved: china), "China")
        XCTAssertEqual(try XCTUnwrap(Provider.openrouter.keySpec).initialChoice(saved: nil), "", "Nothing to choose")
    }

    func testMissingKeyReadsAsSignedOut() async {
        let store = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        let result = await APIKeyClient(provider: .deepseek, keys: store).fetch()
        XCTAssertEqual(result, .failure(.signedOut(Provider.deepseek.signInHint)))
    }

    @MainActor
    func testBalancesStayOutOfTheMenuBarAndHighestShowsOne() async throws {
        let defaults = makeDefaults()
        defaults.set(["claude", "cursor", "deepseek"], forKey: "enabledProviders")
        let balance = try DeepSeekParser.snapshot(from: fixture("deepseek-balance"))
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [
                StaticClient(provider: .deepseek, snapshot: balance),
                StaticClient(provider: .claude, snapshot: meterSnapshot(.claude, used: 30)),
                StaticClient(provider: .cursor, snapshot: meterSnapshot(.cursor, used: 80)),
            ],
            cache: SnapshotCache(directory: makeFolder())
        )
        await store.refresh(force: true)
        XCTAssertEqual(Set(store.menuMeters.map(\.provider)), [.claude, .cursor])
        XCTAssertEqual(MenuBarLayout.displayed(store.menuMeters, style: .highest).map(\.provider), [.cursor])

        store.settings.setShowsInMenuBar(.cursor, false)
        XCTAssertEqual(store.menuMeters.map(\.provider), [.claude])
        XCTAssertEqual(AppSettings(defaults: defaults).hiddenFromMenuBar, [.cursor], "Choice persists")
    }

    @MainActor
    func testPopoverListsConnectedFirst() async throws {
        let defaults = makeDefaults()
        defaults.set(["claude", "cursor"], forKey: "enabledProviders")
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [
                StaticClient(provider: .claude, snapshot: meterSnapshot(.claude, used: 30)),
                FailingClient(provider: .cursor, error: .signedOut(Provider.cursor.signInHint)),
            ],
            cache: SnapshotCache(directory: makeFolder())
        )
        await store.refresh(force: true)
        XCTAssertEqual(store.connectedProviders, [.claude])
        XCTAssertEqual(store.disconnectedProviders, [.cursor])
    }

    @MainActor
    func testMacPopoverRanksAnExhaustedSecondarySessionFirst() {
        let defaults = makeDefaults()
        defaults.set(["claude", "cursor"], forKey: "enabledProviders")
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: makeFolder()))
        var urgent = meterSnapshot(.claude, used: 10)
        urgent.windows.append(.init(id: "session", kind: .session, title: "5-hour", usedPercent: 100, resetsAt: .now.addingTimeInterval(3600), windowSeconds: 5 * 3600))
        store.statuses[.claude] = .live(urgent)
        store.statuses[.cursor] = .live(meterSnapshot(.cursor, used: 80))
        XCTAssertEqual(store.connectedProviders, [.claude, .cursor])
        XCTAssertEqual(store.statuses[.claude]?.snapshot?.usedPercent, 10)
    }

    @MainActor
    func testMacMenuBarDoesNotPresentAnElapsedWindowAsCurrentUsage() throws {
        let defaults = makeDefaults()
        defaults.set(["claude", "cursor"], forKey: "enabledProviders")
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: makeFolder()))
        var pending = meterSnapshot(.claude, used: 100)
        pending.resetsAt = .distantPast
        pending.windows[0].resetsAt = .distantPast
        store.statuses[.claude] = .live(pending)
        store.statuses[.cursor] = .live(meterSnapshot(.cursor, used: 80))
        let meter = try XCTUnwrap(store.menuMeters.first { $0.provider == .claude })
        XCTAssertEqual(meter.displayValue, "—")
        XCTAssertTrue(meter.isStale)
        XCTAssertEqual(meter.usedPercent, 100, "The recorded measurement is retained")
        XCTAssertTrue(MenuBarLayout.tooltip(for: [meter]).contains("Reset · awaiting reading"))
        XCTAssertTrue(meter.accessibilityText.contains("Reset · awaiting reading"))
        XCTAssertEqual(MenuBarLayout.displayed(store.menuMeters, style: .highest).first?.provider, .cursor)
    }

    @MainActor
    func testTheMenuBarResetCapturesShowAnEmptyMeterAndItsLiveFallback() throws {
        let defaults = makeDefaults()
        defaults.set(["openai"], forKey: "enabledProviders")
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: makeFolder()))
        let now = Date.now
        let openai = try XCTUnwrap(SampleData.snapshots(now: now).first { $0.provider == .openai })
        store.statuses[.openai] = .live(DebugSnapshots.resetFixture(openai, now: now, everyWindow: true))
        let empty = try XCTUnwrap(store.menuMeters.first { $0.provider == .openai })
        XCTAssertTrue(empty.isAwaitingReading)
        XCTAssertEqual(empty.drawnUsedPercent, 0)
        store.statuses[.openai] = .live(DebugSnapshots.resetFixture(openai, now: now, everyWindow: false))
        let fallback = try XCTUnwrap(store.menuMeters.first { $0.provider == .openai })
        XCTAssertFalse(fallback.isAwaitingReading)
        XCTAssertNotNil(fallback.windowLabel)
    }

    @MainActor
    func testMacPresentationClockCrossesResetAndStaleBoundariesWithoutFetching() throws {
        let defaults = makeDefaults()
        defaults.set(["claude", "cursor"], forKey: "enabledProviders")
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: makeFolder()))
        let now = Date.now
        var urgent = meterSnapshot(.claude, used: 100)
        urgent.fetchedAt = now
        urgent.resetsAt = now.addingTimeInterval(10)
        urgent.windows[0].resetsAt = urgent.resetsAt
        store.statuses[.claude] = .live(urgent)
        store.statuses[.cursor] = .live(meterSnapshot(.cursor, used: 80))
        store.checkedAt = [.claude: now, .cursor: now]
        store.ageReadings(at: now)
        XCTAssertEqual(store.nextPresentationDate(after: now), now.addingTimeInterval(10))
        XCTAssertEqual(MenuBarLayout.displayed(store.menuMeters, style: .highest).first?.provider, .claude)
        store.ageReadings(at: now.addingTimeInterval(10))
        XCTAssertEqual(store.menuMeters.first { $0.provider == .claude }?.displayValue, "—")
        XCTAssertEqual(MenuBarLayout.displayed(store.menuMeters, style: .highest).first?.provider, .cursor)
        store.ageReadings(at: now.addingTimeInterval(3601))
        XCTAssertTrue(store.presentationStatus(for: .cursor).isStale)
        XCTAssertTrue(store.menuMeters.allSatisfy(\.isStale))
        XCTAssertFalse(store.statuses[.cursor]!.isStale, "Presentation cannot rewrite collector state")
        XCTAssertNil(store.lastAttempt, "The presentation clock never calls providers")
    }

    private func meterSnapshot(_ provider: Provider, used: Double) -> QuotaSnapshot {
        QuotaSnapshot(
            provider: provider, usedPercent: used, resetsAt: nil, fetchedAt: .now, primaryTitle: "Weekly",
            windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)]
        )
    }
}

private struct StaticClient: ProviderClient {
    let provider: Provider
    let snapshot: QuotaSnapshot
    func fetch() async -> Result<QuotaSnapshot, ProviderError> { .success(snapshot) }
}

private struct FailingClient: ProviderClient {
    let provider: Provider
    let error: ProviderError
    func fetch() async -> Result<QuotaSnapshot, ProviderError> { .failure(error) }
}
