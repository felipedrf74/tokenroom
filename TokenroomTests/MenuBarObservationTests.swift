import SwiftUI
import XCTest
@testable import Tokenroom

@MainActor
final class MenuBarObservationTests: XCTestCase {
    @MainActor
    private final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        var count: Int { waiting.count }

        func wait() async {
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            let all = waiting
            waiting = []
            all.forEach { $0.resume() }
        }
    }

    @MainActor
    private final class Watch {
        let store: QuotaStore
        let gate = Gate()
        var reads = 0
        var applied: [MenuBarReading] = []
        var observation: BatchedObservation<MenuBarReading>?

        init(store: QuotaStore, settle: (@Sendable () async -> Void)? = nil) {
            self.store = store
            let gate = gate
            observation = BatchedObservation(
                settle: settle ?? { await gate.wait() },
                read: { [unowned self] in
                    self.reads += 1
                    return MenuBarReading(store)
                },
                apply: { [unowned self] in self.applied.append($0) }
            )
            observation?.start()
        }
    }

    private let moment = Date.now
    private let week: TimeInterval = 7 * 86_400

    private func weekly(_ used: Double, _ provider: Provider, resetsIn: TimeInterval = 3 * 86_400) throws -> QuotaSnapshot {
        try QuotaSnapshot.headlined(by: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used,
            resetsAt: moment.addingTimeInterval(resetsIn), windowSeconds: week)], provider: provider, fetchedAt: moment)
    }

    private func makeStore(_ used: [Provider: Double], style: MenuBarStyle = .percents) throws -> QuotaStore {
        let suite = "tokenroom.tests.menubar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(used.keys.map(\.rawValue), forKey: "enabledProviders")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: defaults)
        settings.menuStyle = style
        let store = QuotaStore(settings: settings, clients: [], cache: SnapshotCache(directory: folder))
        for (provider, percent) in used {
            store.statuses[provider] = .live(try weekly(percent, provider))
            store.checkedAt[provider] = moment
        }
        store.ageReadings(at: moment)
        return store
    }

    private func turns(_ count: Int = 200) async {
        for _ in 0..<count { await Task.yield() }
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        var turns = 0
        while !condition(), turns < 20_000 {
            turns += 1
            await Task.yield()
        }
        XCTAssertTrue(condition(), "The batch never got there", file: file, line: line)
    }

    private func settle(_ watch: Watch, reads: Int, file: StaticString = #filePath, line: UInt = #line) async {
        await until({ watch.gate.count == 1 }, file: file, line: line)
        watch.gate.open()
        await until({ watch.reads == reads }, file: file, line: line)
    }

    private func value(_ watch: Watch, _ provider: Provider) -> String? {
        watch.applied.last?.meters.first { $0.provider == provider }?.valueText
    }

    func testCompactCardAnnouncesPaceButSuppressesThePreResetAmount() throws {
        var snapshot = try weekly(45, .claude)
        snapshot.windows.append(QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 100, resetsAt: nil))
        let pace = Pace(verdict: .ahead, delta: 20, elapsedFraction: 0.25, resetsAt: moment.addingTimeInterval(3600), runsOutAt: nil, severity: .tight)
        var card = ProviderCard(provider: .claude, status: .live(snapshot), checkedAt: moment, pace: pace, isCompact: true, date: moment)
        let spoken = card.compactDescription(snapshot)
        XCTAssertTrue(spoken.contains(pace.caption(now: moment)), spoken)
        XCTAssertTrue(spoken.contains("55% left"), spoken)
        XCTAssertEqual(spoken.components(separatedBy: "Fable weekly").count, 2)
        snapshot.windows[0].resetsAt = moment.addingTimeInterval(-1)
        snapshot.windows[1].usedPercent = 38
        snapshot.windows.append(QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 100, resetsAt: moment.addingTimeInterval(600)))
        card.status = .live(snapshot)
        let reset = card.compactDescription(snapshot)
        XCTAssertTrue(reset.contains("awaiting reading"), reset)
        XCTAssertFalse(reset.contains("55%"), reset)
        XCTAssertFalse(reset.contains("45%"), reset)
        XCTAssertFalse(reset.contains(pace.caption(now: moment)), reset)
    }

    func testPairedMenusAndPopoverAnnounceThePendingWeeklyResetOnce() throws {
        let store = try makeStore([.claude: 45])
        var snapshot = try weekly(45, .claude, resetsIn: 0)
        snapshot.windows += [
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 100, resetsAt: moment.addingTimeInterval(600)),
            QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 38, resetsAt: nil),
        ]
        store.statuses[.claude] = .live(snapshot)
        let card = ProviderCard(provider: .claude, status: .live(snapshot), checkedAt: moment, pace: nil, date: moment)
        let popover = PopoverProviderView(card: card, style: .orbit)
        let primary = RelayWindow(snapshot.windows[0])
        var descriptions = [popover.summaryAccessibility(card.limitingWindow ?? primary)]
        for style in MenuBarStyle.allCases {
            store.settings.menuStyle = style
            let meter = try XCTUnwrap(store.menuMeters.first)
            XCTAssertEqual(meter.weeklyPair?.other.id, "limit-0")
            descriptions.append(MenuBarLayout.tooltip(for: [meter]))
        }
        for text in descriptions {
            XCTAssertTrue(text.contains("Weekly"), text)
            XCTAssertEqual(text.components(separatedBy: "Reset · awaiting reading").count, 2, text)
            XCTAssertTrue(text.contains("62% left"), text)
            XCTAssertFalse(text.contains("45%"), text)
            XCTAssertFalse(text.contains("55%"), text)
        }
    }

    func testClaudeDoesNotInventASessionFromAnInactiveOrEmptyBucket() throws {
        for (fields, used) in [
            (#""five_hour":{"utilization":0}"#, nil as Double?),
            (#""five_hour":{"utilization":0,"is_active":true}"#, 0),
            (#""five_hour":{"utilization":64,"is_active":false}"#, nil),
            (#""five_hour":{"utilization":64},"limits":[{"kind":"five_hour","is_active":false}]"#, nil),
            (#""limits":[{"kind":"five_hour","is_active":true,"percent":0}]"#, 0),
            (#""limits":[{"kind":"five_hour","is_active":true,"percent":39}]"#, 39),
            (#""five_hour":{"utilization":15}"#, 15)
        ] {
            let json = "{\"seven_day\":{\"utilization\":40}," + fields + "}"
            let snapshot = try ClaudeParser.snapshot(from: Data(json.utf8), fetchedAt: moment)
            XCTAssertEqual(snapshot.windows.first { $0.kind == .session }?.usedPercent, used)
        }
        let bridge = ClaudeBridgeReading(weeklyUsed: 40, weeklyResetsAt: nil, sessionUsed: 0, sessionResetsAt: nil, at: moment)
        XCTAssertEqual(bridge.windows(now: moment).map(\.id), ["weekly"])
    }

    func testWeeklyPairKeepsTheReachedLimitAndTracksChangesInTheOtherModel() throws {
        let store = try makeStore([.claude: 100, .cursor: 96])
        var snapshot = try weekly(100, .claude)
        snapshot.windows += [
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 70, resetsAt: moment.addingTimeInterval(600)),
            QuotaWindow(id: "seven_day_opus", kind: .weekly, title: "Opus weekly", usedPercent: 20, resetsAt: nil),
            QuotaWindow(id: "limit-2", kind: .weekly, title: "Fable weekly", usedPercent: 38, resetsAt: nil),
        ]
        store.statuses[.claude] = .live(snapshot)
        let first = try XCTUnwrap(MenuBarLayout.displayed(store.menuMeters, style: .highest).first)
        XCTAssertEqual(first.provider, .claude)
        XCTAssertEqual(first.displayValue, "100%")
        XCTAssertEqual(first.weeklyPair?.otherName, "Fable")
        XCTAssertEqual(first.weeklyPair?.leftPercent, "62%")
        XCTAssertEqual(first.weeklyPair?.balanceTitle, "Fable")
        XCTAssertEqual(first.weeklyPair?.exhaustedTitle, "General")
        XCTAssertEqual(MenuBarLayout.compactText(for: [first]), "Claude Weekly 100% · Fable ⊘ 62% left")
        XCTAssertNil(first.weeklyPair?.reachedSession)
        XCTAssertEqual(first.weeklyPair?.hasBlockedBalance, true)
        XCTAssertEqual(first.weeklyPair?.sharedLimit?.id, "weekly")
        XCTAssertEqual(first.accessibilityText, "Claude Weekly 100% used, Fable weekly 62% left, blocked by Weekly limit")
        snapshot.windows[3].usedPercent = 99.9
        snapshot.windows[1].usedPercent = 100
        store.statuses[.claude] = .live(snapshot)
        let updated = try XCTUnwrap(store.menuMeters.first { $0.provider == .claude })
        XCTAssertNotEqual(first, updated)
        XCTAssertEqual(updated.weeklyPair?.leftText, "<1% left")
        XCTAssertEqual(updated.weeklyPair?.leftPercent, "<1%")
        XCTAssertEqual(updated.weeklyPair?.reachedSession?.id, "session")
        XCTAssertEqual(ReadingText.headline(updated.weeklyPair?.other, now: moment), "<100%")
        XCTAssertTrue(updated.accessibilityText.contains("5-hour limit reached"))
        XCTAssertEqual(updated.weeklyPair?.reachedName, "Weekly+5h")
        snapshot.windows[0].usedPercent = 99.6
        snapshot.windows[1].usedPercent = 10
        store.statuses[.claude] = .live(snapshot)
        let nearly = try XCTUnwrap(store.menuMeters.first { $0.provider == .claude })
        XCTAssertNil(nearly.weeklyPair)
        XCTAssertEqual(nearly.displayValue, "<100%")
        for style in MenuBarStyle.allCases {
            let size = NSHostingView(rootView: MenuBarLabel(meters: [updated], style: style)).fittingSize
            XCTAssertLessThan(size.width, 120)
            XCTAssertLessThanOrEqual(size.height, TokenroomTokens.menuRowHeight)
        }
    }

    func testClaudeSessionIndicatorFollowsReportedUsageAndClearsWhenAbsent() throws {
        let store = try makeStore([.claude: 100])
        for (session, blocked) in [(#","five_hour":{"utilization":100}"#, true),
                                   ("", false), (#","five_hour":null"#, false),
                                   (#","five_hour":{"utilization":15}"#, false)] {
            let json = """
            {"seven_day":{"utilization":100},"limits":[{"scope":{"model":{"display_name":"Fable"}},"percent":38}]\(session)}
            """
            let snapshot = try ClaudeParser.snapshot(from: Data(json.utf8), fetchedAt: moment)
            store.statuses[.claude] = .live(snapshot)
            let meter = try XCTUnwrap(store.menuMeters.first)
            let pair = try XCTUnwrap(meter.weeklyPair)
            XCTAssertEqual(pair.leftText, "62% left")
            XCTAssertEqual(pair.reachedSession != nil, blocked)
            XCTAssertEqual(meter.accessibilityText.contains("5-hour"), blocked)
        }
    }

    func testSessionLimitAloneShowsTheSeparateWeeklyBalanceUntilReset() throws {
        let reset = moment.addingTimeInterval(600)
        for (provider, sessionID, firstID, otherID) in [
            (Provider.claude, "session", "weekly", "limit-0"),
            (.antigravity, "gemini-5h", "gemini-weekly", "3p-weekly"),
            (.antigravity, "3p-5h", "3p-weekly", "gemini-weekly"),
        ] {
            let snapshot = try QuotaSnapshot.headlined(by: [
                QuotaWindow(id: firstID, kind: .weekly, title: "Weekly", usedPercent: 45, resetsAt: nil),
                QuotaWindow(id: otherID, kind: .weekly, title: "Other weekly", usedPercent: 38, resetsAt: nil),
                QuotaWindow(id: sessionID, kind: .session, title: "Session", usedPercent: 100, resetsAt: reset),
            ], provider: provider, fetchedAt: moment)
            var reading = RelayProvider(provider: provider, status: .live(snapshot), checkedAt: moment)
            let pair = try XCTUnwrap(reading.weeklyPair(now: moment))
            XCTAssertEqual(pair.full.id, sessionID)
            XCTAssertEqual(pair.other.id, otherID)
            XCTAssertEqual(pair.leftText, "62% left")
            XCTAssertEqual(pair.reachedName, "5-hour")
            XCTAssertNil(reading.weeklyPair(now: reset))
            reading.windows.removeAll { $0.id == otherID }
            let sameGroup = try XCTUnwrap(reading.weeklyPair(now: moment))
            XCTAssertEqual(sameGroup.other.id, firstID)
            XCTAssertTrue(sameGroup.hasBlockedBalance)
            XCTAssertEqual(sameGroup.leftText, "55% left")
            XCTAssertNil(reading.weeklyPair(now: reset))
        }
    }

    func testPopoverReadsEachLimitAndResetOnceAlongsideTheBalance() throws {
        var snapshot = try weekly(100, .claude)
        snapshot.windows += [
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 100, resetsAt: moment.addingTimeInterval(3600)),
            QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 38, resetsAt: moment.addingTimeInterval(7200)),
        ]
        let card = ProviderCard(provider: .claude, status: .live(snapshot), checkedAt: moment, pace: nil, date: moment)
        let popover = PopoverProviderView(card: card, style: .classic)
        let spoken = popover.summaryAccessibility(RelayWindow(snapshot.windows[0]))
        for window in snapshot.windows {
            let item = RelayWindow(window)
            XCTAssertEqual(spoken.components(separatedBy: item.displayTitle).count, 2, spoken)
            XCTAssertTrue(spoken.contains(ReadingText.limitingSummary(item, now: moment)), spoken)
        }
        XCTAssertTrue(spoken.contains("Fable weekly · 62% left"))
    }

    func testGeneralBalanceKeepsItsOwnSessionAndOtherWarnings() throws {
        let store = try makeStore([.claude: 40])
        var snapshot = try weekly(40, .claude)
        snapshot.windows += [
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 100, resetsAt: moment.addingTimeInterval(3600)),
            QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 100, resetsAt: nil),
            QuotaWindow(id: "seven_day_opus", kind: .weekly, title: "Opus weekly", usedPercent: 100, resetsAt: nil),
        ]
        store.statuses[.claude] = .live(snapshot)
        let meter = try XCTUnwrap(store.menuMeters.first)
        let pair = try XCTUnwrap(meter.weeklyPair)
        XCTAssertEqual(pair.blockedSession?.id, "session")
        XCTAssertNil(pair.reachedSession)
        XCTAssertEqual(pair.reachedName, "Fable")
        XCTAssertEqual(pair.additionalWarning, "Opus weekly limit reached")
        XCTAssertTrue(meter.accessibilityText.contains("Opus weekly limit reached"))
        snapshot.windows[2].usedPercent = 38
        store.statuses[.claude] = .live(snapshot)
        let onlySession = try XCTUnwrap(store.menuMeters.first)
        XCTAssertTrue(onlySession.accessibilityText.contains("Weekly 40% used"))
        XCTAssertTrue(onlySession.accessibilityText.contains("Fable weekly 62% left"))
        XCTAssertTrue(onlySession.accessibilityText.contains("Opus weekly limit reached"))
    }

    func testModelIntervalBlocksOnlyItsOwnMiniMaxBalance() throws {
        let snapshot = try QuotaSnapshot.headlined(by: [
            QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 100, resetsAt: nil),
            QuotaWindow(id: "video-weekly", kind: .weekly, title: "Video weekly", usedPercent: 30, resetsAt: nil),
            QuotaWindow(id: "video-interval", kind: .session, title: "Video", usedPercent: 100, resetsAt: nil, windowSeconds: 36_000),
        ], provider: .minimax, fetchedAt: moment)
        let provider = RelayProvider(provider: .minimax, status: .live(snapshot), checkedAt: moment)
        let pair = try XCTUnwrap(provider.weeklyPair(now: moment))
        XCTAssertEqual(pair.balanceName, "Video 10h full")
        XCTAssertEqual(pair.leftText, "70% left")
        XCTAssertNil(pair.reachedSession)
    }

    func testNearlyFullSessionKeepsTheFractionalBalance() {
        let session = RelayWindow(id: "session", kind: "session", title: "Session", used: 99.6, resetsAt: nil)
        XCTAssertEqual(ReadingText.headline(session, now: moment), "<100%")
        XCTAssertEqual(ReadingText.limitingSummary(session, now: moment), "5-hour · <1% left")
    }

    func testRemainingPercentKeepsExhaustionDistinctFromNearlyEmpty() {
        for (used, expected) in [(0.0, "100%"), (0.4, ">99%"), (37.5, "62%"), (99.6, "<1%"), (100, "0%")] {
            XCTAssertEqual(WeeklyPair.remainingPercent(used: used), expected)
        }
    }

    func testWeeklyRingTracksTheExactBalanceEvenWhenTheLabelRounds() throws {
        let store = try makeStore([.claude: 100])
        var snapshot = try weekly(100, .claude)
        snapshot.windows.append(QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 0, resetsAt: nil))
        for (used, left, label) in [(0.0, 1.0, "100%"), (0.4, 0.996, ">99%"), (38, 0.62, "62%"), (99.6, 0.004, "<1%")] {
            snapshot.windows[1].usedPercent = used
            store.statuses[.claude] = .live(snapshot)
            let pair = try XCTUnwrap(store.menuMeters.first?.weeklyPair)
            XCTAssertEqual(pair.remainingFraction, left, accuracy: 0.00001)
            XCTAssertEqual(pair.leftPercent, label)
        }
        snapshot.windows[1].usedPercent = 100
        store.statuses[.claude] = .live(snapshot)
        XCTAssertNil(store.menuMeters.first?.weeklyPair)
    }

    func testQuotaLabelTrimsWhitespaceBeforeEllipsis() {
        XCTAssertEqual(MenuBarLayout.quotaLabel("Opus 5.5"), "Opus…")
        XCTAssertEqual(MenuBarLayout.quotaLabel("Fable Extended 2"), "Fable…")
        XCTAssertEqual(MenuBarLayout.quotaLabel("Gemini"), "Gemini")
    }

    func testPreviewRanksAllProvidersAndIncludesAWeeklyBalanceBeyondTheFirstFour() throws {
        let store = try makeStore([.claude: 100])
        var snapshot = try weekly(100, .claude)
        snapshot.windows.append(QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 38, resetsAt: nil))
        store.statuses[.claude] = .live(snapshot)
        let pair = try XCTUnwrap(store.menuMeters.first)
        let others = [Provider.openai, .grok, .cursor, .copilot].map {
            MenuMeter(provider: $0, valueText: "40", remaining: 60, usedPercent: 40, isStale: false, isPlaceholder: false)
        }
        let meters = others + [pair]
        XCTAssertEqual(MenuBarLayout.preview(meters, style: .highest), [pair])
        for style in [MenuBarStyle.meters, .percents] {
            XCTAssertEqual(MenuBarLayout.preview(meters, style: style), Array(others.prefix(3)) + [pair])
            XCTAssertEqual(MenuBarLayout.preview([pair] + others, style: style), [pair] + Array(others.prefix(3)))
            XCTAssertEqual(MenuBarLayout.preview(others, style: style), others)
        }
    }

    func testDualMetersStayInQuotaOrderWhilePercentStylesFollowUrgency() async throws {
        let store = try makeStore([.claude: 24, .cursor: 40], style: .meters)
        var snapshot = try weekly(24, .claude)
        snapshot.windows.append(QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 61, resetsAt: nil))
        store.statuses[.claude] = .live(snapshot)
        let watch = Watch(store: store)
        let meter = try XCTUnwrap(watch.applied.last?.meters.first { $0.provider == .claude })
        XCTAssertEqual(meter.tracks?.outer.id, "weekly")
        XCTAssertEqual(meter.tracks?.inner.id, "limit-0")
        XCTAssertNil(meter.weeklyPair)
        XCTAssertEqual(meter.accessibilityText, "Claude Weekly 24% used, Fable weekly 61% used")
        XCTAssertEqual(MenuBarLayout.tooltip(for: [meter]), meter.accessibilityText)
        let size = NSHostingView(rootView: MenuBarLabel(meters: [meter], style: .meters)).fittingSize
        XCTAssertLessThanOrEqual(size.width, 37)
        XCTAssertLessThanOrEqual(size.height, TokenroomTokens.menuRowHeight)
        let others = [Provider.openai, .grok, .cursor, .copilot].map {
            MenuMeter(provider: $0, valueText: "40", remaining: 60, usedPercent: 40, isStale: false, isPlaceholder: false)
        }
        XCTAssertEqual(MenuBarLayout.preview(others + [meter], style: .meters), Array(others.prefix(3)) + [meter])

        snapshot.windows[0].usedPercent = 30
        store.statuses[.claude] = .live(snapshot)
        await settle(watch, reads: 2)
        let updated = try XCTUnwrap(watch.applied.last?.meters.first { $0.provider == .claude })
        XCTAssertEqual(updated.displayValue, meter.displayValue)
        XCTAssertNotEqual(updated, meter)
        XCTAssertEqual(updated.tracks?.outer.used, 30)
        store.settings.menuStyle = .percents
        await settle(watch, reads: 3)
        let percent = try XCTUnwrap(watch.applied.last?.meters.first { $0.provider == .claude })
        XCTAssertNil(percent.tracks)
        XCTAssertEqual(percent.displayValue, "61%")
        XCTAssertEqual(percent.windowLabel, "Fable weekly")
        store.settings.menuStyle = .highest
        await settle(watch, reads: 4)
        let highest = try XCTUnwrap(watch.applied.last)
        XCTAssertEqual(MenuBarLayout.displayed(highest.meters, style: highest.style), [percent])
    }

    func testCursorPopoverRetainsResetAndForecastInsteadOfRepeatingAnAggregate() throws {
        let start = moment.addingTimeInterval(-9 * 86400)
        let end = moment.addingTimeInterval(21 * 86400)
        var snapshot = try weekly(30, .cursor)
        snapshot.resetsAt = end
        snapshot.windows = [
            QuotaWindow(id: "cycle", kind: .billingCycle, title: "This cycle", usedPercent: 30, resetsAt: end, startsAt: start),
            QuotaWindow(id: "cursor-models", kind: .pool, title: "Cursor Models", usedPercent: 30, resetsAt: end, startsAt: start),
            QuotaWindow(id: "other-models", kind: .pool, title: "Other Models", usedPercent: 12, resetsAt: end, startsAt: start),
        ]
        let compact = ProviderCard(provider: .cursor, status: .live(snapshot), checkedAt: moment, pace: nil, isCompact: true, date: moment)
        let description = compact.compactDescription(snapshot)
        XCTAssertFalse(description.contains("Cursor Models 30%"), description)
        XCTAssertTrue(description.contains(ReadingText.caption(RelayWindow(snapshot.windows[0]), now: moment)), description)
        snapshot.windows[2].usedPercent = 65
        snapshot.windows[0].usedPercent = 65
        snapshot.usedPercent = 65
        let other = RelayWindow(snapshot.windows[2])
        let forecast = try XCTUnwrap(UsageRanking.pace(for: other, isStale: false, history: nil, now: moment))
        let card = ProviderCard(provider: .cursor, status: .live(snapshot), checkedAt: moment, pace: nil,
                                windowPaces: [other.id: forecast], date: moment)
        XCTAssertEqual(card.limitingWindow?.id, other.id)
        let orbit = PopoverProviderView(card: card, style: .orbit)
        let summary = orbit.summaryAccessibility(other)
        XCTAssertTrue(summary.contains("May run out at"), summary)
        XCTAssertFalse(summary.contains("Cursor Models 30%"), summary)
    }

    func testCursorProjectedShortfallRetainsMenuUrgencyWithOneOrTwoGroups() throws {
        let store = try makeStore([.cursor: 60, .claude: 22], style: .meters)
        let end = moment.addingTimeInterval(24 * 86400)
        let start = moment.addingTimeInterval(-6 * 86400)
        var snapshot = try weekly(60, .cursor)
        snapshot.windows = [
            QuotaWindow(id: "cycle", kind: .billingCycle, title: "This cycle", usedPercent: 60, resetsAt: end, startsAt: start),
            QuotaWindow(id: "cursor-models", kind: .pool, title: "Cursor Models", usedPercent: 60, resetsAt: end),
        ]
        for count in 1...2 {
            if count == 2 {
                snapshot.windows.append(QuotaWindow(id: "other-models", kind: .pool, title: "Other Models", usedPercent: 12, resetsAt: end))
            }
            store.statuses[.cursor] = .live(snapshot)
            let groupPace = try XCTUnwrap(store.windowPaces(for: .cursor, now: moment)["cursor-models"])
            XCTAssertEqual(groupPace.elapsedFraction, 0.2, accuracy: 0.00001)
            let meter = try XCTUnwrap(MenuBarLayout.displayed(store.menuMeters, style: .highest).first)
            XCTAssertEqual(meter.provider, .cursor)
            XCTAssertEqual(meter.windowLabel, "Cursor Models")
            XCTAssertEqual(meter.tracks != nil, count == 2)
            XCTAssertGreaterThan(meter.urgency, 0)
            XCTAssertEqual(try XCTUnwrap(meter.runsOutAt).timeIntervalSince(moment), 4 * 86400, accuracy: 1)
        }
    }

    private func liveFixture(_ name: String, _ parser: (Data, Date) throws -> QuotaSnapshot) throws -> QuotaSnapshot {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json")
        let reference = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
        var snapshot = try parser(Data(contentsOf: path), reference)
        snapshot.fetchedAt = moment
        for index in snapshot.windows.indices {
            let window = snapshot.windows[index]
            let duration = window.windowSeconds ?? (window.kind == .session ? 18000 : week)
            snapshot.windows[index].resetsAt = moment.addingTimeInterval(duration * 0.4)
            if window.startsAt != nil {
                snapshot.windows[index].startsAt = moment.addingTimeInterval(-duration * 0.6)
            }
        }
        snapshot.resetsAt = snapshot.windows.first?.resetsAt
        return snapshot
    }

    func testMenuMetersFollowReportedQuotasAcrossProviderReaders() throws {
        let cases: [(QuotaSnapshot, [String])] = try [
            (liveFixture("antigravity-remote", AntigravityParser.snapshot), ["gemini-weekly", "3p-weekly"]),
            (liveFixture("agy-usage", AntigravityParser.snapshot), ["gemini-weekly", "3p-5h"]),
            (liveFixture("claude-usage", ClaudeParser.snapshot), ["weekly", "session"]),
            (liveFixture("openai-secondary-weekly", OpenAIParser.snapshot), ["weekly", "session"]),
            (liveFixture("openai-spend-control", OpenAIParser.snapshot), ["weekly", "spend"]),
            (liveFixture("openai-weekly-primary", OpenAIParser.snapshot), []),
            (liveFixture("copilot-user-free") { try CopilotParser.snapshot(from: $0, fetchedAt: $1) }, ["chat", "completions"]),
            (liveFixture("copilot-user-pro") { try CopilotParser.snapshot(from: $0, fetchedAt: $1) }, []),
            (liveFixture("grok-credits", GrokParser.snapshot), ["primary", "on-demand"]),
            (liveFixture("grok-credits-zero", GrokParser.snapshot), []),
            (liveFixture("grok-bot-usage", GrokBotParser.snapshot), []),
            (liveFixture("cursor-usage", CursorParser.snapshot), ["cursor-models", "other-models"]),
            (liveFixture("devin-user-status", DevinParser.snapshot), ["weekly", "daily"]),
            (liveFixture("zai-quota", ZaiParser.snapshot), ["weekly", "session"]),
            (liveFixture("kimi-usages", KimiCodeParser.snapshot), ["weekly", "session"]),
            (liveFixture("minimax-token-plan") { try MiniMaxParser.snapshot(from: $0, fetchedAt: $1) }, ["weekly", "session"]),
            (liveFixture("opencode-go-usage", OpenCodeGoParser.snapshot), ["weekly", "monthly"]),
        ]
        for (snapshot, expected) in cases {
            let provider = snapshot.provider
            let store = try makeStore([provider: 0], style: .meters)
            store.statuses[provider] = .live(snapshot)
            let meter = try XCTUnwrap(store.menuMeters.first, provider.rawValue)
            let shown = meter.tracks.map { [$0.outer, $0.inner] } ?? []
            XCTAssertEqual(shown.map(\.id), expected, provider.rawValue)
            if expected.last == "spend" { XCTAssertEqual(meter.secondBarPace, .unavailable) }
            for window in shown {
                XCTAssertTrue(meter.accessibilityText.contains(window.displayTitle), provider.rawValue)
            }
        }
    }

    func testAntigravityKeepsBothModelGroupsWhenAWeeklyReadingIsMissing() throws {
        let store = try makeStore([.antigravity: 0], style: .meters)
        var snapshot = try liveFixture("agy-usage", AntigravityParser.snapshot)
        snapshot.windows[0].resetsAt = moment.addingTimeInterval(-1)
        store.statuses[.antigravity] = .live(snapshot)
        let tracks = try XCTUnwrap(store.menuMeters.first?.tracks)
        XCTAssertEqual(tracks.outer.id, "gemini-5h")
        XCTAssertEqual(tracks.inner.id, "3p-5h")
        snapshot.windows.removeLast()
        store.statuses[.antigravity] = .live(snapshot)
        XCTAssertNil(store.menuMeters.first?.tracks)
    }

    func testSharedPlanKeepsCappedGrokExtraWithoutRepeatingItsAliases() throws {
        let store = try makeStore([.grok: 13, .grokBot: 13, .cursor: 13], style: .meters)
        store.settings.sharedXSource = .grok
        let snapshot = try liveFixture("grok-credits", GrokParser.snapshot)
        XCTAssertNil(snapshot.windows[1].startsAt)
        store.statuses[.grok] = .live(snapshot)
        XCTAssertEqual(store.menuMeters.map(\.provider), [.grok])
        let meter = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(meter.tracks?.inner.id, "on-demand")
        XCTAssertEqual(meter.secondBarPace, .onTrack)
        let plan = try XCTUnwrap(store.relayEnvelope(at: moment).usageProviders.first)
        XCTAssertEqual(plan.quotaTracks(now: moment)?.inner.id, "on-demand")
        for source in [Provider.grokBot, .cursor] {
            store.settings.sharedXSource = source
            XCTAssertEqual(store.menuMeters.count, 2)
            XCTAssertTrue(store.menuMeters.allSatisfy { $0.tracks == nil })
            let extra = try XCTUnwrap(store.menuMeters.first { $0.provider == .grok })
            XCTAssertEqual(extra.barPace, meter.secondBarPace)
        }
    }

    func testCalmShortSessionDoesNotDisplaceAnUrgentOrStableSecondModel() throws {
        let store = try makeStore([.claude: 30], style: .meters)
        var snapshot = try weekly(30, .claude, resetsIn: 2 * 86400)
        snapshot.windows += [
            QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 95,
                        resetsAt: moment.addingTimeInterval(2 * 86400), windowSeconds: week),
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 6,
                        resetsAt: moment.addingTimeInterval(17100), windowSeconds: 18000),
        ]
        for (fable, session, expected) in [(95.0, 6.0, "limit-0"), (40, 6, "limit-0"), (95, 81, "limit-0"), (40, 96, "session")] {
            snapshot.windows[1].usedPercent = fable
            snapshot.windows[2].usedPercent = session
            store.statuses[.claude] = .live(snapshot)
            let meter = try XCTUnwrap(store.menuMeters.first)
            XCTAssertEqual(meter.tracks?.outer.id, "weekly")
            XCTAssertEqual(meter.tracks?.inner.id, expected)
        }
    }

    func testThirdUrgentQuotaReplacesTheSecondBarAndKeepsItsNameInTheTooltip() throws {
        let store = try makeStore([.claude: 30, .openai: 25, .antigravity: 36], style: .meters)
        for provider in [Provider.claude, .openai, .antigravity] {
            let codex = provider == .openai
            let gemini = provider == .antigravity
            var snapshot = try weekly(30, provider)
            if gemini { snapshot.windows[0].id = "gemini-weekly" }
            let second = codex ? "session" : gemini ? "3p-weekly" : "limit-0"
            let third = codex ? "code-review" : gemini ? "gemini-5h" : "session"
            snapshot.windows += [
                QuotaWindow(id: second, kind: codex ? .session : .weekly, title: codex ? "5-hour" : "Model weekly", usedPercent: 25, resetsAt: nil),
                QuotaWindow(id: third, kind: codex ? .weekly : .session, title: codex ? "Code review" : "5-hour", usedPercent: 96, resetsAt: nil),
            ]
            store.statuses[provider] = .live(snapshot)
            let meter = try XCTUnwrap(store.menuMeters.first { $0.provider == provider })
            XCTAssertEqual(meter.tracks?.outer.id, snapshot.windows[0].id)
            XCTAssertEqual(meter.tracks?.inner.id, third)
            XCTAssertTrue(meter.accessibilityText.contains("25% used"))
            snapshot.windows[2].usedPercent = 40
            store.statuses[provider] = .live(snapshot)
            XCTAssertEqual(store.menuMeters.first { $0.provider == provider }?.tracks?.inner.id, second)
        }
    }

    func testDualMetersKeepTheRemainingLabelAndAdditionalWarningsAtALimit() throws {
        let store = try makeStore([.claude: 24], style: .meters)
        var snapshot = try weekly(24, .claude)
        snapshot.windows += [
            QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 100, resetsAt: nil),
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 100, resetsAt: nil),
            QuotaWindow(id: "seven_day_opus", kind: .weekly, title: "Opus weekly", usedPercent: 100, resetsAt: nil),
        ]
        store.statuses[.claude] = .live(snapshot)
        let meter = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(meter.tracks?.outer.id, "weekly")
        XCTAssertEqual(meter.tracks?.inner.id, "limit-0")
        XCTAssertEqual(meter.weeklyPair?.hasBlockedBalance, true)
        XCTAssertEqual(meter.accessibilityText, "Claude Weekly 76% left, Fable weekly 100% used, blocked by 5-hour limit, Opus weekly limit reached")
        let size = NSHostingView(rootView: MenuBarLabel(meters: [meter], style: .meters)).fittingSize
        XCTAssertLessThanOrEqual(size.width, 95)
        XCTAssertLessThanOrEqual(size.height, TokenroomTokens.menuRowHeight)
    }

    func testDualMetersFallBackToTheCurrentQuotaOnResetOrAging() throws {
        let store = try makeStore([.openai: 24], style: .meters)
        var snapshot = try weekly(24, .openai)
        snapshot.windows.append(QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 100,
                                            resetsAt: moment.addingTimeInterval(600)))
        store.statuses[.openai] = .live(snapshot)
        XCTAssertEqual(store.menuMeters.first?.tracks?.inner.id, "session")
        store.ageReadings(at: moment.addingTimeInterval(601))
        let reset = try XCTUnwrap(store.menuMeters.first)
        XCTAssertNil(reset.tracks)
        XCTAssertNil(reset.weeklyPair)
        XCTAssertEqual(reset.displayValue, "24%")
        XCTAssertTrue(reset.accessibilityText.contains("5-hour: Reset · awaiting reading"))

        snapshot.windows[1].resetsAt = nil
        snapshot.windows[1].observedAt = moment.addingTimeInterval(-ReadingFreshness.staleAfter)
        store.statuses[.openai] = .live(snapshot)
        let current = try XCTUnwrap(store.menuMeters.first)
        XCTAssertNil(current.tracks)
        XCTAssertEqual(current.accessibilityText, "OpenAI 24% used")
        store.statuses[.openai] = .stale(snapshot)
        let cached = try XCTUnwrap(store.menuMeters.first)
        XCTAssertNil(cached.tracks)
        XCTAssertTrue(cached.isStale)
        XCTAssertTrue(cached.accessibilityText.contains("last reading"))
    }

    func testQuotaLabelKeepsItsWidthAcrossSingleAndDoubleDigitBalances() throws {
        let store = try makeStore([.claude: 100])
        var snapshot = try weekly(100, .claude)
        snapshot.windows.append(QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 38, resetsAt: nil))
        store.statuses[.claude] = .live(snapshot)
        let healthy = try XCTUnwrap(store.menuMeters.first)
        snapshot.windows[1].usedPercent = 91
        store.statuses[.claude] = .live(snapshot)
        let low = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(healthy.weeklyPair?.leftPercent, "62%")
        XCTAssertEqual(low.weeklyPair?.leftPercent, "9%")
        XCTAssertEqual(MenuBarLayout.tooltip(for: [low]), "Claude Weekly 100% used, Fable weekly 9% left, blocked by Weekly limit")
        for style in MenuBarStyle.allCases {
            let before = NSHostingView(rootView: MenuBarLabel(meters: [healthy], style: style)).fittingSize
            let after = NSHostingView(rootView: MenuBarLabel(meters: [low], style: style)).fittingSize
            XCTAssertEqual(before.width, after.width, accuracy: 1)
            XCTAssertLessThanOrEqual(before.width, 95)
            XCTAssertLessThanOrEqual(after.height, TokenroomTokens.menuRowHeight)
        }
    }

    func testWeeklyPairWorksInBothDirectionsAndExpiresWithEitherReading() throws {
        let reset = moment.addingTimeInterval(600)
        var reading = RelayProvider(provider: .antigravity, status: .live(try QuotaSnapshot.headlined(by: [
            QuotaWindow(id: "gemini-weekly", kind: .weekly, title: "Gemini weekly", usedPercent: 0.1, resetsAt: reset),
            QuotaWindow(id: "3p-weekly", kind: .weekly, title: "Other models weekly", usedPercent: 100, resetsAt: reset),
        ], provider: .antigravity, fetchedAt: moment)), checkedAt: moment)
        let pair = try XCTUnwrap(reading.weeklyPair(now: moment))
        XCTAssertEqual(pair.fullName, "Other")
        XCTAssertEqual(pair.otherName, "Gemini")
        XCTAssertEqual(pair.leftText, ">99% left")
        reading.windows[1].used = 0
        XCTAssertNil(reading.weeklyPair(now: moment))
        reading.windows[0].used = 100
        XCTAssertEqual(reading.weeklyPair(now: moment)?.leftText, "100% left")
        XCTAssertNil(reading.weeklyPair(now: reset))
        reading.windows[1].used = 100
        XCTAssertNil(reading.weeklyPair(now: moment))
        reading.windows[1].used = 45
        for index in reading.windows.indices {
            reading.windows[index].observedAt = moment.addingTimeInterval(-ReadingFreshness.staleAfter - 1)
            XCTAssertNil(reading.weeklyPair(now: moment))
            reading.windows[index].observedAt = nil
        }
        reading.state = "stale"
        XCTAssertNil(reading.weeklyPair(now: moment))
        reading.state = "live"
        reading.windows[1].metered = false
        XCTAssertNil(reading.weeklyPair(now: moment))
        reading.windows[1].metered = true
        reading.windows[1].kind = "session"
        XCTAssertNil(reading.weeklyPair(now: moment))
    }

    func testClaudeDoesNotOfferSubLimitsAsIndependentWeeks() throws {
        let store = try makeStore([.claude: 100])
        var snapshot = try weekly(100, .claude)
        snapshot.windows += [
            QuotaWindow(id: "seven_day_opus", kind: .weekly, title: "Opus weekly", usedPercent: 40, resetsAt: nil),
            QuotaWindow(id: "seven_day_sonnet", kind: .weekly, title: "Sonnet weekly", usedPercent: 10, resetsAt: nil),
        ]
        store.statuses[.claude] = .live(snapshot)
        XCTAssertNil(try XCTUnwrap(store.menuMeters.first).weeklyPair)
        snapshot.windows.append(QuotaWindow(id: "limit-1", kind: .weekly, title: "Fable weekly", usedPercent: 100, resetsAt: nil))
        store.statuses[.claude] = .live(snapshot)
        XCTAssertNil(try XCTUnwrap(store.menuMeters.first).weeklyPair)
        snapshot.windows[0].usedPercent = 40
        snapshot.windows[1].usedPercent = 100
        store.statuses[.claude] = .live(snapshot)
        let pair = try XCTUnwrap(store.menuMeters.first?.weeklyPair)
        XCTAssertEqual(pair.fullName, "Fable")
        XCTAssertEqual(pair.otherName, "Weekly")
        XCTAssertEqual(pair.balanceTitle, "General")
        XCTAssertEqual(pair.exhaustedTitle, "Fable")
        XCTAssertEqual(pair.leftText, "60% left")
    }

    func testPrimarySessionSurvivesACompactModelName() throws {
        let store = try makeStore([.minimax: 100])
        let reset = moment.addingTimeInterval(3600)
        let snapshot = try QuotaSnapshot.headlined(by: [
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 100, resetsAt: reset, windowSeconds: 36_000),
            QuotaWindow(id: "minimax-m2-weekly", kind: .weekly, title: "MiniMax-M2 weekly", usedPercent: 100, resetsAt: reset),
            QuotaWindow(id: "video-weekly", kind: .weekly, title: "Video weekly", usedPercent: 35, resetsAt: reset),
        ], provider: .minimax, fetchedAt: moment)
        store.statuses[.minimax] = .live(snapshot)
        let meter = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(meter.weeklyPair?.compactReachedName, "Mini…+10h")
        XCTAssertTrue(meter.accessibilityText.contains("MiniMax-M2 weekly 100% used"))
        XCTAssertTrue(meter.accessibilityText.contains("10-hour limit reached"))
    }

    func testMenuIdentifiesBothAntigravitySessionsWhenOneWeekHasRoom() throws {
        let store = try makeStore([.antigravity: 100])
        let reset = moment.addingTimeInterval(3600)
        var snapshot = try QuotaSnapshot.headlined(by: [
            QuotaWindow(id: "gemini-weekly", kind: .weekly, title: "Gemini weekly", usedPercent: 0, resetsAt: reset),
            QuotaWindow(id: "gemini-5h", kind: .session, title: "Gemini session", usedPercent: 100, resetsAt: reset),
            QuotaWindow(id: "3p-weekly", kind: .weekly, title: "Other models weekly", usedPercent: 100, resetsAt: reset),
            QuotaWindow(id: "3p-5h", kind: .session, title: "Other models session", usedPercent: 100, resetsAt: reset),
        ], provider: .antigravity, fetchedAt: moment)
        store.statuses[.antigravity] = .live(snapshot)
        let meter = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(meter.weeklyPair?.reachedName, "Other+5h")
        XCTAssertEqual(meter.weeklyPair?.balanceName, "Gemini 5h full")
        XCTAssertEqual(meter.weeklyPair?.reachedSession?.id, "3p-5h")
        XCTAssertEqual(meter.weeklyPair?.hasBlockedBalance, true)
        XCTAssertEqual(meter.weeklyPair?.leftPercent, "100%")
        XCTAssertTrue(meter.accessibilityText.contains("Gemini weekly 100% left"))
        XCTAssertTrue(meter.accessibilityText.contains("Gemini 5-hour limit reached"))
        XCTAssertTrue(meter.accessibilityText.contains("Other models 5-hour limit reached"))
        for style in MenuBarStyle.allCases {
            let size = NSHostingView(rootView: MenuBarLabel(meters: [meter], style: style)).fittingSize
            XCTAssertLessThan(size.width, 135)
            XCTAssertLessThanOrEqual(size.height, TokenroomTokens.menuRowHeight)
        }
        let index = try XCTUnwrap(snapshot.windows.firstIndex { $0.id == "3p-5h" })
        snapshot.windows[index].usedPercent = 30
        store.statuses[.antigravity] = .live(snapshot)
        let crossed = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(crossed.weeklyPair?.reachedName, "Other")
        XCTAssertNil(crossed.weeklyPair?.reachedSession)
        XCTAssertEqual(crossed.weeklyPair?.hasBlockedBalance, true)
        XCTAssertTrue(crossed.accessibilityText.contains("Gemini 5-hour limit reached"))
        XCTAssertFalse(crossed.accessibilityText.contains("Other models 5-hour limit reached"))
    }

    func testMenuStopsShowingTheOtherWeekWhenItsObservationAgesOut() throws {
        let store = try makeStore([.claude: 24])
        var snapshot = try weekly(24, .claude)
        snapshot.windows.append(QuotaWindow(id: "limit-6", kind: .weekly, title: "Fable weekly", usedPercent: 100,
                                            resetsAt: nil, observedAt: moment.addingTimeInterval(20 - ReadingFreshness.staleAfter)))
        store.statuses[.claude] = .live(snapshot)
        XCTAssertEqual(store.menuMeters.first?.weeklyPair?.otherName, "Weekly")
        XCTAssertEqual(store.menuMeters.first?.weeklyPair?.leftText, "76% left")
        XCTAssertLessThan(store.nextPresentationDate(after: moment), moment.addingTimeInterval(21))
        store.ageReadings(at: moment.addingTimeInterval(21))
        XCTAssertNil(store.menuMeters.first?.weeklyPair)
    }

    func testSharedPlanReplacesThreeMenuMetersAndRestoresOriginalConnections() throws {
        let store = try makeStore([.grok: 13, .grokBot: 66, .cursor: 41])
        store.settings.enabled = Set(XSubscription.connections)
        store.settings.sharedXSource = .grok
        XCTAssertEqual(store.connectedProviders, [.grok])
        XCTAssertEqual(store.menuMeters.map(\.valueText), ["13"])
        XCTAssertTrue(store.menuMeters[0].accessibilityText.contains(XSubscription.name))
        XCTAssertEqual(store.relayEnvelope(at: moment).usageProviders.map(\.name), [XSubscription.name])
        store.settings.sharedXSource = nil
        XCTAssertEqual(Set(store.menuMeters.map(\.provider)), Set(XSubscription.connections))
    }

    func testStartingReadsOnceAndShowsWhatTheStoreHolds() async throws {
        let store = try makeStore([.claude: 10, .cursor: 40], style: .meters)
        let watch = Watch(store: store)
        XCTAssertEqual(watch.reads, 1)
        XCTAssertEqual(watch.applied, [MenuBarReading(store)])
        XCTAssertEqual(watch.applied.first?.style, .meters)
        XCTAssertEqual(Set(watch.applied.first?.meters.map(\.provider) ?? []), [.claude, .cursor])
        await turns()
        XCTAssertEqual(watch.reads, 1, "Nothing changed, so nothing is read again")
        XCTAssertEqual(watch.gate.count, 0)
    }

    func testABurstIsReadOnceAndEndsOnItsLastState() async throws {
        let store = try makeStore([.claude: 10, .cursor: 40])
        let watch = Watch(store: store)
        for percent in [20.0, 30, 45, 61] {
            store.statuses[.claude] = .live(try weekly(percent, .claude))
            store.checkedAt[.claude] = moment
            await turns(5)
        }
        store.settings.menuStyle = .highest
        store.statuses[.cursor] = .live(try weekly(77, .cursor))
        await turns()
        XCTAssertEqual(watch.reads, 1, "The burst is still settling")
        XCTAssertEqual(watch.gate.count, 1, "One batch for the whole burst")

        watch.gate.open()
        await until { watch.reads == 2 }
        XCTAssertEqual(watch.applied.count, 2)
        XCTAssertEqual(watch.applied.last, MenuBarReading(store))
        XCTAssertEqual(value(watch, .claude), "61")
        XCTAssertEqual(value(watch, .cursor), "77")
        XCTAssertEqual(watch.applied.last?.style, .highest)

        await turns()
        XCTAssertEqual(watch.reads, 2, "The read that ends a batch starts no other")
        XCTAssertEqual(watch.gate.count, 0)
    }

    func testAChangeAfterABatchStartsTheNext() async throws {
        let store = try makeStore([.claude: 10])
        let watch = Watch(store: store)
        store.statuses[.claude] = .live(try weekly(25, .claude))
        await settle(watch, reads: 2)
        XCTAssertEqual(value(watch, .claude), "25")

        store.statuses[.claude] = .live(try weekly(26, .claude))
        await settle(watch, reads: 3)
        XCTAssertEqual(value(watch, .claude), "26")

        store.statuses[.claude] = .signedOut("Run claude login")
        await settle(watch, reads: 4)
        XCTAssertEqual(watch.applied.last?.meters, [], "A signed-out provider leaves the menu bar")
    }

    func testAChangeMadeWhileABatchSettlesIsInItsRead() async throws {
        let store = try makeStore([.claude: 10])
        let watch = Watch(store: store)
        store.statuses[.claude] = .live(try weekly(25, .claude))
        await until { watch.gate.count == 1 }
        store.statuses[.claude] = .live(try weekly(90, .claude))
        store.settings.menuStyle = .meters
        await turns()
        XCTAssertEqual(watch.gate.count, 1)
        watch.gate.open()
        await until { watch.reads == 2 }
        XCTAssertEqual(value(watch, .claude), "90")
        XCTAssertEqual(watch.applied.last?.style, .meters)
        await turns()
        XCTAssertEqual(watch.reads, 2)
    }

    func testTheStyleAloneStartsABatch() async throws {
        let store = try makeStore([.claude: 10, .cursor: 40])
        let watch = Watch(store: store)
        store.settings.menuStyle = .meters
        await settle(watch, reads: 2)
        XCTAssertEqual(watch.applied.last?.style, .meters)
        XCTAssertEqual(watch.applied.last?.meters, watch.applied.first?.meters)

        store.settings.setShowsInMenuBar(.cursor, false)
        await settle(watch, reads: 3)
        XCTAssertEqual(watch.applied.last?.meters.map(\.provider), [.claude])
    }

    func testWhatTheMenuBarDoesNotShowStartsNoBatch() async throws {
        let store = try makeStore([.claude: 10])
        let watch = Watch(store: store)
        store.lastAttempt = moment
        store.isRefreshing = true
        store.settings.popoverStyle = .classic
        await turns()
        XCTAssertEqual(watch.reads, 1)
        XCTAssertEqual(watch.gate.count, 0)
    }

    func testAnUnchangedReadingComesBackEqual() async throws {
        let store = try makeStore([.claude: 10])
        let watch = Watch(store: store)
        store.statuses[.claude] = .live(try weekly(10, .claude))
        await settle(watch, reads: 2)
        XCTAssertEqual(watch.applied.count, 2)
        XCTAssertEqual(watch.applied[0], watch.applied[1], "The status item draws nothing again for an equal reading")
    }

    func testAgingMarksTheMeterStaleWithItsAge() async throws {
        let store = try makeStore([.openai: 78])
        let watch = Watch(store: store)
        XCTAssertEqual(watch.applied.last?.meters.first?.isStale, false)
        XCTAssertEqual(MenuBarLayout.tooltip(for: watch.applied.last?.meters ?? []), "OpenAI 78% used")

        store.ageReadings(at: moment.addingTimeInterval(2 * 3600))
        await settle(watch, reads: 2)
        let meter = try XCTUnwrap(watch.applied.last?.meters.first)
        XCTAssertTrue(meter.isStale)
        XCTAssertEqual(MenuBarLayout.tooltip(for: [meter]), "OpenAI 78% used, last reading 2h ago")

        store.statuses[.openai] = .live(try QuotaSnapshot.headlined(by: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 80,
            resetsAt: moment.addingTimeInterval(3 * 86_400), windowSeconds: week)], provider: .openai, fetchedAt: moment.addingTimeInterval(2 * 3600)))
        store.checkedAt[.openai] = moment.addingTimeInterval(2 * 3600)
        await settle(watch, reads: 3)
        let fresh = try XCTUnwrap(watch.applied.last?.meters.first)
        XCTAssertFalse(fresh.isStale)
        XCTAssertEqual(MenuBarLayout.tooltip(for: [fresh]), "OpenAI 80% used")
    }

    func testAResetLeavesTheMeterAwaitingItsReading() async throws {
        let store = try makeStore([.claude: 64])
        store.statuses[.claude] = .live(try weekly(64, .claude, resetsIn: 600))
        let watch = Watch(store: store)
        XCTAssertEqual(watch.applied.last?.meters.first?.displayValue, "64%")

        store.ageReadings(at: moment.addingTimeInterval(601))
        await settle(watch, reads: 2)
        let meter = try XCTUnwrap(watch.applied.last?.meters.first)
        XCTAssertTrue(meter.isAwaitingReading)
        XCTAssertEqual(meter.displayValue, "—")
        XCTAssertEqual(meter.drawnUsedPercent, 0)
    }

    func testAStatusItemWidthFollowsTheReadingItWasGiven() async throws {
        let store = try makeStore([.claude: 10, .cursor: 40, .openai: 5])
        let watch = Watch(store: store)
        let wide = try XCTUnwrap(watch.applied.last)
        store.settings.menuStyle = .highest
        await settle(watch, reads: 2)
        let narrow = try XCTUnwrap(watch.applied.last)
        let widths = [wide, narrow].map { reading in
            NSHostingView(rootView: MenuBarLabel(meters: reading.meters, style: reading.style)).fittingSize.width
        }
        XCTAssertGreaterThan(widths[0], widths[1], "Three columns are wider than the most urgent one alone")
        XCTAssertEqual(MenuBarLayout.displayed(narrow.meters, style: narrow.style).map(\.provider), [.cursor])
        XCTAssertEqual(MenuBarLayout.tooltip(for: narrow.meters).split(separator: "\n").count, 3, "The tooltip still names every provider")
    }

    func testTheDefaultWindowDeliversTheLastStateOfABurst() async throws {
        let store = try makeStore([.claude: 10])
        let watch = Watch(store: store, settle: BatchedObservation<MenuBarReading>.defaultSettle)
        let began = ContinuousClock.now
        for percent in stride(from: 11.0, through: 30, by: 1) {
            store.statuses[.claude] = .live(try weekly(percent, .claude))
            await Task.yield()
        }
        let burst = ContinuousClock.now - began
        let deadline = ContinuousClock.now + .seconds(5)
        while value(watch, .claude) != "30", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(value(watch, .claude), "30")
        XCTAssertEqual(watch.applied.last, MenuBarReading(store))
        if burst < .milliseconds(40) {
            XCTAssertEqual(watch.reads, 2, "Twenty changes inside one window are one read")
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(watch.applied.last, MenuBarReading(store))
        XCTAssertLessThanOrEqual(watch.reads, 21)
    }

    func testAnObservationThatIsGoneReadsNothing() async throws {
        let store = try makeStore([.claude: 10])
        let watch = Watch(store: store)
        watch.observation = nil
        store.statuses[.claude] = .live(try weekly(50, .claude))
        await turns()
        XCTAssertEqual(watch.reads, 1)
        XCTAssertEqual(watch.gate.count, 0)
    }

    func testMostUrgentOnlyPrefersLiveReadingsOverStaleOnes() throws {
        let store = try makeStore([.claude: 100, .cursor: 40], style: .highest)
        store.statuses[.claude] = .stale(try weekly(100, .claude))
        store.checkedAt[.claude] = moment.addingTimeInterval(-7200)
        XCTAssertEqual(MenuBarLayout.displayed(store.menuMeters, style: .highest).map(\.provider), [.cursor],
                       "A stale 100% reading must not hide a live reading in Most urgent only")

        store.statuses[.cursor] = .stale(try weekly(40, .cursor))
        store.checkedAt[.cursor] = moment.addingTimeInterval(-7200)
        XCTAssertEqual(MenuBarLayout.displayed(store.menuMeters, style: .highest).map(\.provider), [.claude],
                       "When every reading is stale, Most urgent only still shows the highest cached reading")
    }

    func testIndeterminateMetersDrawANeutralDashUnlikeZeroPercent() throws {
        let placeholder = MenuMeter(provider: .claude, valueText: "--", remaining: 100, usedPercent: 0, isStale: false, isPlaceholder: true)
        XCTAssertEqual(placeholder.accessibilityText, "Claude awaiting reading")

        let zero = try meterPixels(MenuUsageBar(usedPercent: 0, color: .blue, isIndeterminate: false))
        let indeterminate = try meterPixels(MenuUsageBar(usedPercent: 0, color: .blue, isIndeterminate: true))
        XCTAssertNotEqual(zero, indeterminate, "Loading/reset meters must look distinct from a real 0% reading")
    }

    func testStartupPaceUsesTheFirstReliableIntervalAcrossDurations() {
        let cases: [(Double, PaceTone)] = [(4.9, .onTrack), (5, .onTrack), (5.5, .early(10)), (8, .early(39)),
                                          (15, .early(70)), (85, .early(99))]
        for seconds in [18000.0, 604800, 2592000] {
            for elapsed in [0.0, 0.005, 0.01, 0.0499, 0.05] {
                for (used, expected) in cases {
                    let reset = moment.addingTimeInterval((1 - elapsed) * seconds)
                    let window = RelayWindow(id: "quota", kind: "pool", title: "Usage", used: used, resetsAt: reset, periodSec: seconds)
                    let pace = UsageRanking.pace(for: window, isStale: false, history: nil, now: moment)
                    let tone = PaceTone.reading(window: window, pace: pace, now: moment)
                    XCTAssertEqual(tone, expected, "Usage \(used), elapsed \(elapsed), duration \(seconds)")
                    if used <= 5 { XCTAssertTrue(tone.warning.isEmpty) }
                    if used == 85 { XCTAssertEqual(tone.color(), TokenroomTokens.usageCritical) }
                }
            }
        }
    }

    func testFreshMetersHaveColorBeforeForecastsArePublished() throws {
        let store = try makeStore([.openai: 3], style: .meters)
        for (elapsed, used, expected) in [(0.5, 0.0, PaceTone.onTrack), (0.50, 3, .onTrack), (0.02, 2, .onTrack),
                                          (0.02, 85, .early(99)), (0.5, 50.1, .onTrack)] {
            store.statuses[.openai] = .live(try weekly(used, .openai, resetsIn: (1 - elapsed) * week))
            let meter = try XCTUnwrap(store.menuMeters.first)
            XCTAssertEqual(meter.barPace, expected)
            if elapsed < Pace.minimumElapsed || used < Pace.minimumUsed { XCTAssertNil(meter.runsOutAt) }
        }
    }

    func testActivityIgnoresInvisiblePaceChangesWithinTheRefreshInterval() {
        let base = SessionActivityState(used: 65, resetsAt: moment.addingTimeInterval(3600), isStale: false, checkedAt: moment)
        for (from, to, refresh) in [(1, 15, false), (81, 99, false), (15, 17, true), (79, 80, true)] {
            var old = base
            old.paceTone = .early(from)
            var next = base
            next.paceTone = .early(to)
            next.checkedAt = moment.addingTimeInterval(30)
            XCTAssertEqual(LiveActivityFreshness.needsUpdate(from: old, to: next, now: moment.addingTimeInterval(30)), refresh)
            next.checkedAt = moment.addingTimeInterval(LiveActivityFreshness.checkStep)
            XCTAssertTrue(LiveActivityFreshness.needsUpdate(from: old, to: next, now: moment.addingTimeInterval(LiveActivityFreshness.checkStep)))
        }
    }

    func testPaceToneColorsFollowTimeLostBeforeReset() throws {
        let store = try makeStore([.openai: 65], style: .meters)
        for (elapsed, expected) in [(0.72, PaceTone.onTrack), (0.61, .early(16)), (0.48, .early(50)), (0.17, .early(89))] {
            store.statuses[.openai] = .live(try weekly(65, .openai, resetsIn: (1 - elapsed) * week))
            let meter = try XCTUnwrap(store.menuMeters.first)
            XCTAssertEqual(meter.drawnUsedPercent, 65)
            XCTAssertEqual(meter.barPace, expected)
        }
        XCTAssertEqual(PaceTone.onTrack.color(), TokenroomTokens.usageHealthy)
        XCTAssertNotEqual(PaceTone.onTrack.color(secondary: true), PaceTone.onTrack.color())
        XCTAssertEqual(PaceTone.early(10).color(), TokenroomTokens.usageWatch)
        XCTAssertNotEqual(PaceTone.early(30).color(), PaceTone.early(40).color())
        XCTAssertEqual(PaceTone.early(89).color(secondary: true), TokenroomTokens.usageCritical)
        XCTAssertEqual(PaceTone.reading(used: 100, pace: nil, now: moment), .exhausted)
        XCTAssertEqual(PaceTone.reading(used: 70, pace: nil, now: moment), .unavailable)
    }

    func testPairedBarsUseIndependentResetDatesAndKeepBalanceOnHover() throws {
        let store = try makeStore([.claude: 65], style: .meters)
        var snapshot = try weekly(65, .claude, resetsIn: 0.28 * week)
        snapshot.windows.append(QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly",
                                            usedPercent: 65, resetsAt: moment.addingTimeInterval(0.83 * week)))
        store.statuses[.claude] = .live(snapshot)
        let early = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(early.barPace, .onTrack)
        XCTAssertEqual(early.secondBarPace, .early(89))
        XCTAssertTrue(early.accessibilityText.contains("Fable weekly 65% used · high risk"))
        snapshot.windows[0].usedPercent = 100
        snapshot.windows[1].usedPercent = 38
        snapshot.windows[1].resetsAt = moment.addingTimeInterval(0.28 * week)
        store.statuses[.claude] = .live(snapshot)
        let reached = try XCTUnwrap(store.menuMeters.first)
        XCTAssertEqual(reached.barPace, .exhausted)
        XCTAssertEqual(reached.secondBarPace, .onTrack)
        XCTAssertTrue(MenuBarLayout.tooltip(for: [reached]).contains("Fable weekly 62% left"))
        let label = MenuBarLabel(meters: [reached], style: .meters)
        XCTAssertLessThanOrEqual(NSHostingView(rootView: label).fittingSize.width, 46)
        store.ageReadings(at: moment.addingTimeInterval(7200))
        let stale = try XCTUnwrap(store.menuMeters.first)
        XCTAssertNil(stale.tracks)
        XCTAssertEqual(stale.barPace, .unavailable)
    }

    func testMenuMeterRowKeepsItsWidthAcrossDisplaysWithoutANewReading() throws {
        let pair = QuotaTracks(
            outer: RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 40, resetsAt: nil),
            inner: RelayWindow(id: "session", kind: "session", title: "Session", used: 20, resetsAt: nil)
        )
        let meters = [Provider.claude, .openai, .antigravity, .cursor].map {
            MenuMeter(provider: $0, valueText: "40", remaining: 60, usedPercent: 40, isStale: false,
                      isPlaceholder: false, tracks: $0 == .openai ? nil : pair)
        }
        for count in 1...meters.count {
            let label = MenuBarLabel(meters: Array(meters.prefix(count)), style: .meters)
            let sizes = try [CGFloat(1), 2].map { scale in
                let renderer = ImageRenderer(content: label.environment(\.displayScale, scale))
                renderer.scale = scale
                return CGFloat(try XCTUnwrap(renderer.cgImage).width) / scale
            }
            XCTAssertEqual(sizes[0], sizes[1])
        }
    }

    func testMenuMetersKeepVisibleFillAndDistinctEndpoints() throws {
        for scale: CGFloat in [1, 2] {
            func pixels(_ used: Double) throws -> [[UInt8]] {
                try meterPixels(MenuUsageBar(usedPercent: used, color: .blue), scale: scale)
            }
            let empty = try pixels(0)
            let full = try pixels(100)
            XCTAssertEqual(full.count, Int(18 * scale))
            XCTAssertEqual(full.first?.count, Int(9 * scale) * 4)
            XCTAssertNotEqual(try pixels(0.1), empty)
            XCTAssertNotEqual(try pixels(99.9), full)
            XCTAssertEqual(try pixels(110), full)
        }
    }

    func testMenuMeterFillFollowsThePercentageInWholePixels() {
        let well: CGFloat = 14
        for scale: CGFloat in [1, 2] {
            let pixels = well * scale
            XCTAssertEqual(MeterLayout.pixelFillLength(usedPercent: 0, total: well, scale: scale), 0)
            XCTAssertEqual(MeterLayout.pixelFillLength(usedPercent: 0.1, total: well, scale: scale), 1 / scale)
            XCTAssertEqual(MeterLayout.pixelFillLength(usedPercent: 50, total: well, scale: scale), well / 2)
            XCTAssertEqual(MeterLayout.pixelFillLength(usedPercent: 99.9, total: well, scale: scale), (pixels - 1) / scale)
            XCTAssertEqual(MeterLayout.pixelFillLength(usedPercent: 100, total: well, scale: scale), well)
            for used in stride(from: 1.0, through: 99, by: 1) {
                let drawn = MeterLayout.pixelFillLength(usedPercent: used, total: well, scale: scale) * scale
                XCTAssertEqual(drawn, drawn.rounded())
                XCTAssertLessThanOrEqual(abs(drawn - pixels * used / 100), 1, "\(used)% at \(scale)x")
            }
        }
    }

    func testMenuMeterColorFollowsTheUsedPercentage() {
        XCTAssertEqual(TokenroomTokens.usageColor(usedPercent: 12, isStale: false), TokenroomTokens.usageHealthy)
        XCTAssertEqual(TokenroomTokens.usageColor(usedPercent: 60, isStale: false), TokenroomTokens.usageWatch)
        XCTAssertEqual(TokenroomTokens.usageColor(usedPercent: 80, isStale: false), TokenroomTokens.usageTight)
        XCTAssertEqual(TokenroomTokens.usageColor(usedPercent: 95, isStale: false), TokenroomTokens.usageCritical)
    }

    func testSingleAndPairedBarsDrawIdenticalPixelsForEqualUsage() throws {
        for scale: CGFloat in [1, 2] {
            for used: Double in [0, 50, 84, 100] {
                let outer = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: nil)
                let inner = RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly", used: used, resetsAt: nil)
                let tracks = QuotaTracks(outer: outer, inner: inner)
                let color = TokenroomTokens.usageColor(usedPercent: used, isStale: false)
                let single = try meterPixels(MenuUsageBar(usedPercent: used, color: color), scale: scale)
                let pair = try meterPixels(MenuQuotaBars(tracks: tracks), scale: scale)
                XCTAssertEqual(pair.count, single.count)
                for (row, both) in zip(single, pair) {
                    XCTAssertGreaterThan(both.count, row.count * 2)
                    XCTAssertEqual(Array(both.prefix(row.count)), row)
                    XCTAssertEqual(Array(both.suffix(row.count)), row)
                }
            }
        }
    }

    private func meterPixels(_ bar: some View, scale: CGFloat = 2) throws -> [[UInt8]] {
        let renderer = ImageRenderer(content: bar.foregroundStyle(.black).environment(\.displayScale, scale))
        renderer.scale = scale
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (0..<height).map { row in
            let start = row * width * 4
            return Array(data[start..<(start + width * 4)])
        }
    }
}
