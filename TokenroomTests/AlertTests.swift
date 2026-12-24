import XCTest
@testable import Tokenroom

final class AlertTests: XCTestCase {
    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
    private var preferences: AlertPreferences {
        var preferences = AlertPreferences()
        preferences.timeZoneID = "UTC"
        return preferences
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        Calendar.gregorianUTC.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func reading(used: Double, resetsAt: Date? = nil, state: String = "live", banked: BankedResets? = nil) -> RelayProvider {
        RelayProvider(
            id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: state,
            checkedAt: now, fetchedAt: now, primaryWindowID: "weekly",
            windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: resetsAt ?? now.addingTimeInterval(2 * 86_400), periodSec: 7 * 86_400)],
            banked: banked
        )
    }

    private func balance(remaining: Double, reference: Double = 20) -> RelayProvider {
        RelayProvider(
            id: "deepseek", name: "DeepSeek", shortName: "DeepSeek", monogram: "DS", tint: "#4D6BFE", state: "live",
            checkedAt: now, fetchedAt: now, primaryWindowID: "balance-usd",
            windows: [RelayWindow(
                id: "balance-usd", kind: "pool", title: "Balance", used: (1 - remaining / reference) * 100, resetsAt: nil,
                amount: QuotaAmount(used: reference - remaining, limit: reference, remaining: remaining, unit: "usd"), metered: true
            )]
        )
    }

    private func spend(_ spent: Double, resetsAt: Date) -> RelayProvider {
        RelayProvider(
            id: "anthropicOrg", name: "Anthropic API", shortName: "Anthropic API", monogram: "AN", tint: "#B85C38", state: "live",
            checkedAt: now, fetchedAt: now, primaryWindowID: "spend-month",
            windows: [RelayWindow(
                id: "spend-month", kind: "monthly", title: "This month", used: spent / 1000 * 100, resetsAt: resetsAt,
                amount: QuotaAmount(used: spent, limit: 1000, unit: "usd"), metered: true
            )]
        )
    }

    private func session(used: Double, resetsAt: Date) -> RelayProvider {
        RelayProvider(
            id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: "live",
            checkedAt: now, fetchedAt: now, primaryWindowID: "session",
            windows: [RelayWindow(id: "session", kind: "session", title: "Session", used: used, resetsAt: resetsAt, periodSec: 5 * 3600)]
        )
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    func testFirstSightRaisesNothing() {
        XCTAssertTrue(AlertRules.alerts(previous: nil, current: reading(used: 97), preferences: preferences, now: now).isEmpty)
    }

    func testCrossingsAlertOnceAtTheHighestLevel() throws {
        let eighty = AlertRules.alerts(previous: reading(used: 70), current: reading(used: 82), preferences: preferences, now: now)
        XCTAssertEqual(eighty.map(\.level), [80])
        XCTAssertEqual(eighty.first?.title, "Claude: 80% of weekly limit used")
        XCTAssertFalse(try XCTUnwrap(eighty.first).isUrgent)

        let jump = AlertRules.alerts(previous: reading(used: 70), current: reading(used: 97), preferences: preferences, now: now)
        XCTAssertEqual(jump.map(\.level), [95], "A jump past both thresholds sends only the higher one")
        XCTAssertTrue(try XCTUnwrap(jump.first).isUrgent)

        XCTAssertFalse(AlertRules.alerts(previous: reading(used: 85), current: reading(used: 88), preferences: preferences, now: now).contains { $0.kind == .threshold }, "Already past 80% in this window")
        XCTAssertTrue(AlertRules.alerts(previous: reading(used: 70), current: reading(used: 97, state: "stale"), preferences: preferences, now: now).isEmpty, "Only live readings alert")
    }

    func testResetJitterIsTheSameWindow() {
        let reset = now.addingTimeInterval(2 * 86_400)
        let alerts = AlertRules.alerts(previous: reading(used: 85, resetsAt: reset), current: reading(used: 86, resetsAt: reset.addingTimeInterval(180)), preferences: preferences, now: now)
        XCTAssertFalse(alerts.contains { $0.kind == .reset || $0.kind == .threshold }, "Reset times a few minutes apart are one window, not a reset")
    }

    func testAResetAfterHeavyUseSaysSo() throws {
        let oldReset = now.addingTimeInterval(-60)
        let before = reading(used: 91, resetsAt: oldReset)
        let alerts = AlertRules.alerts(previous: before, current: reading(used: 2, resetsAt: now.addingTimeInterval(7 * 86_400)), preferences: preferences, now: now)
        let reset = try XCTUnwrap(alerts.first { $0.kind == .reset })
        XCTAssertEqual(reset.body, "Fresh headroom. It was at 91% before the reset.")
        XCTAssertEqual(reset.id, "evt-claude-weekly-reset-\(AlertRules.instance(oldReset, window: before.windows[0], now: now))", "Named by the window that ended, to the hour for a week")
        XCTAssertEqual(reset.key, "reset")

        var quiet = preferences
        quiet.resets = false
        XCTAssertTrue(AlertRules.alerts(previous: reading(used: 91, resetsAt: oldReset), current: reading(used: 2, resetsAt: now.addingTimeInterval(7 * 86_400)), preferences: quiet, now: now).isEmpty)
        XCTAssertTrue(AlertRules.alerts(previous: reading(used: 40, resetsAt: oldReset), current: reading(used: 2, resetsAt: now.addingTimeInterval(7 * 86_400)), preferences: preferences, now: now).isEmpty, "A light week's reset isn't news")
    }

    func testANewWindowAlreadyPastAThresholdAlerts() {
        let alerts = AlertRules.alerts(previous: reading(used: 30, resetsAt: now.addingTimeInterval(-60)), current: reading(used: 81, resetsAt: now.addingTimeInterval(5 * 3600)), preferences: preferences, now: now)
        XCTAssertEqual(alerts.map(\.kind), [.threshold])
    }

    func testBankedResets() {
        let soon = now.addingTimeInterval(5 * 3600)
        let alerts = AlertRules.alerts(
            previous: reading(used: 10, banked: BankedResets(available: 1, expiries: [soon])),
            current: reading(used: 10, banked: BankedResets(available: 2, expiries: [soon, now.addingTimeInterval(9 * 86_400)])),
            preferences: preferences,
            now: now
        )
        XCTAssertEqual(alerts.map(\.kind), [.bankedNew, .bankedExpiring])
        XCTAssertEqual(alerts.last?.level, 6)
        XCTAssertEqual(alerts.last?.isUrgent, true, "Expiring within 6 hours is worth waking for")

        let later = AlertRules.alerts(
            previous: reading(used: 10, banked: BankedResets(available: 1, expiries: [now.addingTimeInterval(40 * 3600)])),
            current: reading(used: 10, banked: BankedResets(available: 1, expiries: [now.addingTimeInterval(40 * 3600)])),
            preferences: preferences,
            now: now
        )
        XCTAssertEqual(later.map(\.level), [48])
        XCTAssertEqual(later.first?.isUrgent, false)
    }

    func testInstancesRoundToTheHourForLongWindows() {
        let weekly = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 50, resetsAt: nil, periodSec: 7 * 86_400)
        let session = RelayWindow(id: "session", kind: "session", title: "Session", used: 50, resetsAt: nil, periodSec: 5 * 3600)
        let early = utc(2026, 9, 27, 19, 10)
        let late = utc(2026, 9, 27, 19, 25)
        XCTAssertEqual(AlertRules.instance(early, window: weekly), AlertRules.instance(late, window: weekly), "Readings 15 minutes apart name the same week")
        XCTAssertNotEqual(AlertRules.instance(early, window: session), AlertRules.instance(late, window: session), "Sessions keep 10-minute precision")

        let onTheHour = utc(2026, 9, 27, 19)
        XCTAssertEqual(AlertRules.instance(onTheHour, window: weekly), AlertRules.instance(onTheHour), "Both roundings count in 10-minute units")
        let unsized = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 50, resetsAt: nil)
        XCTAssertEqual(AlertRules.instance(early, window: unsized), AlertRules.instance(late, window: unsized), "A week without a reported length is still a week")

        XCTAssertEqual(AlertRules.instance(nil, window: weekly, now: now), "d20721", "No reset: the day names it")
        XCTAssertEqual(AlertRules.instance(nil, window: weekly, now: now.addingTimeInterval(86_400)), "d20722")
        XCTAssertEqual(AlertRules.instance(nil), "open")
    }

    func testBalancesRaiseLowBalanceInsteadOfThresholds() throws {
        let alerts = AlertRules.alerts(previous: balance(remaining: 6), current: balance(remaining: 3), preferences: preferences, now: now)
        XCTAssertEqual(alerts.map(\.kind), [.lowBalance], "Money never raises a percent threshold")
        let alert = try XCTUnwrap(alerts.first)
        XCTAssertEqual(alert.level, 80)
        XCTAssertEqual(alert.key, "lowBalance-80")
        XCTAssertEqual(alert.title, "DeepSeek: balance is low")
        XCTAssertEqual(alert.body, "\(AmountFormat.text(3, unit: "usd")) left of your \(AmountFormat.text(20, unit: "usd")) reference.")
        XCTAssertNil(alert.resetsAt)
        XCTAssertFalse(alert.isUrgent)

        let nearlyOut = AlertRules.alerts(previous: balance(remaining: 6), current: balance(remaining: 0.5), preferences: preferences, now: now)
        XCTAssertEqual(nearlyOut.map(\.key), ["lowBalance-95"])
        XCTAssertEqual(nearlyOut.first?.isUrgent, true)

        var off = preferences
        off.lowBalance = false
        XCTAssertTrue(AlertRules.alerts(previous: balance(remaining: 6), current: balance(remaining: 3), preferences: off, now: now).isEmpty)
    }

    func testASpendBudgetReadsAsSpend() throws {
        let monthEnd = utc(2026, 10, 1)
        let alert = try XCTUnwrap(AlertRules.alerts(previous: spend(700, resetsAt: monthEnd), current: spend(812.5, resetsAt: monthEnd), preferences: preferences, now: now).first)
        XCTAssertEqual(alert.kind, .lowBalance)
        XCTAssertEqual(alert.title, "Anthropic API: 80% of the budget spent")
        XCTAssertEqual(alert.body, "\(AmountFormat.text(812.5, unit: "usd")) of \(AmountFormat.text(1000, unit: "usd")) so far. It resets in 5d 12h.")
        XCTAssertEqual(alert.resetsAt, monthEnd)

        let newMonth = AlertRules.alerts(
            previous: spend(950, resetsAt: now.addingTimeInterval(-60)),
            current: spend(5, resetsAt: utc(2026, 11, 1)),
            preferences: preferences,
            now: now
        )
        XCTAssertTrue(newMonth.isEmpty, "A new month after heavy spend isn't fresh headroom")
    }

    func testALowBalanceAlertReArmsTheNextDay() throws {
        var ledger = AlertLedger()
        ledger.process([balance(remaining: 6)], preferences: preferences, now: now)
        let first = ledger.process([balance(remaining: 3)], preferences: preferences, now: now.addingTimeInterval(600))
        XCTAssertEqual(first.map(\.kind), [.lowBalance])
        ledger.markSent(first.map(\.id), at: now.addingTimeInterval(600))

        ledger.process([balance(remaining: 18)], preferences: preferences, now: now.addingTimeInterval(3600))
        XCTAssertTrue(ledger.process([balance(remaining: 2.8)], preferences: preferences, now: now.addingTimeInterval(2 * 3600)).isEmpty)

        ledger.process([balance(remaining: 18)], preferences: preferences, now: now.addingTimeInterval(86_400))
        let nextDay = ledger.process([balance(remaining: 3)], preferences: preferences, now: now.addingTimeInterval(86_400 + 3600))
        XCTAssertEqual(nextDay.map(\.kind), [.lowBalance])
        XCTAssertNotEqual(nextDay.first?.id, first.first?.id)
    }

    func testNonUrgentAlertsWaitOutQuietHours() throws {
        let late = utc(2026, 9, 25, 23)
        var ledger = AlertLedger()
        ledger.process([reading(used: 70)], preferences: preferences, now: late)
        let raised = ledger.process([reading(used: 82)], preferences: preferences, now: late)
        XCTAssertEqual(raised.map(\.level), [80])
        XCTAssertEqual(ledger.pending.map(\.alert.id), raised.map(\.id), "Raised, not yet sent")
        XCTAssertTrue(ledger.sent.isEmpty)
        XCTAssertTrue(ledger.due(preferences: preferences, now: late).isEmpty, "80% can wait for the morning")

        let morning = utc(2026, 9, 26, 8, 5)
        XCTAssertEqual(ledger.due(preferences: preferences, now: morning).map(\.id), raised.map(\.id))
        ledger.markSent(raised.map(\.id), at: morning)
        XCTAssertTrue(ledger.pending.isEmpty)
        XCTAssertEqual(ledger.sent[raised[0].id], morning)
        XCTAssertTrue(ledger.due(preferences: preferences, now: morning).isEmpty)
    }

    func testUrgentAlertsGoOutDuringQuietHours() throws {
        let late = utc(2026, 9, 25, 23)
        var ledger = AlertLedger()
        ledger.process([reading(used: 70)], preferences: preferences, now: late)
        let raised = ledger.process([reading(used: 97)], preferences: preferences, now: late)
        XCTAssertEqual(try XCTUnwrap(raised.first).isUrgent, true)
        XCTAssertEqual(ledger.due(preferences: preferences, now: late).map(\.id), raised.map(\.id))
    }

    func testAHeldAlertIsDroppedOnceItsWindowResets() {
        let late = utc(2026, 9, 25, 23)
        let sessionEnds = utc(2026, 9, 26, 2)
        var ledger = AlertLedger()
        ledger.process([session(used: 60, resetsAt: sessionEnds)], preferences: preferences, now: late)
        XCTAssertEqual(ledger.process([session(used: 85, resetsAt: sessionEnds)], preferences: preferences, now: late).map(\.kind), [.threshold])

        ledger.process([session(used: 3, resetsAt: utc(2026, 9, 26, 7))], preferences: preferences, now: utc(2026, 9, 26, 3))
        XCTAssertFalse(ledger.pending.contains { $0.alert.kind == .threshold }, "The session it warned about is over")
        XCTAssertEqual(ledger.due(preferences: preferences, now: utc(2026, 9, 26, 8, 5)).map(\.kind), [.reset], "The morning brings the reset instead")
    }

    func testHeldAlertsExpireAfterEighteenHours() {
        var ledger = AlertLedger()
        ledger.process([reading(used: 70)], preferences: preferences, now: now)
        let raised = ledger.process([reading(used: 82)], preferences: preferences, now: now)
        ledger.process([], preferences: preferences, now: now.addingTimeInterval(17 * 3600))
        XCTAssertEqual(ledger.pending.map(\.alert.id), raised.map(\.id))
        ledger.process([], preferences: preferences, now: now.addingTimeInterval(19 * 3600))
        XCTAssertTrue(ledger.pending.isEmpty)
        XCTAssertNil(ledger.sent[raised[0].id], "Dropped, not sent")
    }

    func testShownHereIsRememberedForTwoWeeks() {
        var ledger = AlertLedger()
        ledger.markShownHere(["evt-a"], at: now)
        XCTAssertEqual(ledger.shownHere["evt-a"], now)
        ledger.process([], preferences: preferences, now: now.addingTimeInterval(13 * 86_400))
        XCTAssertNotNil(ledger.shownHere["evt-a"])
        ledger.process([], preferences: preferences, now: now.addingTimeInterval(15 * 86_400))
        XCTAssertNil(ledger.shownHere["evt-a"])
    }

    func testLedgerQueuesEachAlertOnceAndDevicesAgreeOnIDs() {
        var mac = AlertLedger()
        var otherMac = AlertLedger()
        XCTAssertTrue(mac.process([reading(used: 70)], preferences: preferences, now: now).isEmpty)
        XCTAssertTrue(otherMac.process([reading(used: 71)], preferences: preferences, now: now).isEmpty)

        let first = mac.process([reading(used: 82)], preferences: preferences, now: now)
        let second = otherMac.process([reading(used: 83)], preferences: preferences, now: now.addingTimeInterval(90))
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.map(\.id), second.map(\.id), "Two Macs make the same record, so iCloud notifies once")

        XCTAssertTrue(mac.process([reading(used: 75)], preferences: preferences, now: now).isEmpty)
        XCTAssertTrue(mac.process([reading(used: 82)], preferences: preferences, now: now).isEmpty)
        XCTAssertEqual(mac.pending.map(\.alert.id), first.map(\.id))
        mac.markSent(first.map(\.id), at: now)

        XCTAssertTrue(mac.process([reading(used: 10, state: "stale")], preferences: preferences, now: now).isEmpty)
        XCTAssertEqual(mac.lastSeen["claude"]?.windows.first?.used, 82)
        XCTAssertTrue(mac.process([reading(used: 75)], preferences: preferences, now: now).isEmpty)
        XCTAssertTrue(mac.process([reading(used: 84)], preferences: preferences, now: now).isEmpty, "Crossing 80% again in the same week was already sent")
        XCTAssertTrue(mac.pending.isEmpty)

        let expired = mac.process([reading(used: 99, resetsAt: now.addingTimeInterval(22 * 86_400))], preferences: preferences, now: now.addingTimeInterval(20 * 86_400))
        XCTAssertEqual(expired.map(\.level), [95])
        XCTAssertFalse(mac.sent.keys.contains(first[0].id), "IDs are forgotten after two weeks")
    }

    func testALedgerFromAnOlderBuildStillLoads() throws {
        let folder = try makeFolder()
        try Data(#"{"lastSeen":{},"sent":{"evt-claude-weekly-80-2983896":1790337600}}"#.utf8)
            .write(to: folder.appendingPathComponent(AlertLedger.fileName))
        let older = AlertLedger.load(from: folder)
        XCTAssertEqual(older.sent.count, 1)
        XCTAssertTrue(older.pending.isEmpty)
        XCTAssertTrue(older.shownHere.isEmpty)

        var queued = AlertLedger()
        queued.process([reading(used: 70)], preferences: preferences, now: now)
        queued.process([reading(used: 82)], preferences: preferences, now: now)
        queued.markShownHere(queued.pending.map(\.alert.id), at: now)
        queued.save(to: folder)
        XCTAssertEqual(AlertLedger.load(from: folder), queued, "Held alerts survive a relaunch")
    }

    func testQuietHours() {
        var preferences = self.preferences
        let at = { (hour: Int) in Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: hour))! }
        XCTAssertTrue(preferences.isQuiet(at: at(23)))
        XCTAssertTrue(preferences.isQuiet(at: at(3)))
        XCTAssertFalse(preferences.isQuiet(at: at(8)))
        XCTAssertFalse(preferences.isQuiet(at: at(21)))
        let eighty = UsageAlert(id: "a", provider: "claude", kind: .threshold, level: 80, title: "", body: "", isUrgent: false)
        let ninetyFive = UsageAlert(id: "b", provider: "claude", kind: .threshold, level: 95, title: "", body: "", isUrgent: true)
        XCTAssertFalse(preferences.shouldSend(eighty, at: at(23)))
        XCTAssertTrue(preferences.shouldSend(ninetyFive, at: at(23)))

        preferences.timeZoneID = "America/Los_Angeles"
        XCTAssertFalse(preferences.isQuiet(at: at(23)), "23:00 UTC is afternoon in Los Angeles")
        preferences.quietHours = false
        XCTAssertFalse(preferences.isQuiet(at: at(3)))
    }

    func testPreferencesFromAnOlderBuildKeepTheirChoices() throws {
        let saved = Data(#"{"thresholds":[95],"quietHours":false}"#.utf8)
        let preferences = try JSONDecoder().decode(AlertPreferences.self, from: saved)
        XCTAssertEqual(preferences.thresholds, [95])
        XCTAssertFalse(preferences.quietHours)
        XCTAssertTrue(preferences.resets, "Keys an older build didn't write take their defaults")
        XCTAssertTrue(preferences.newModels)
        XCTAssertTrue(preferences.lowBalance)
        XCTAssertNil(preferences.updatedAt, "Never changed since dates were kept")
    }

    func testQuietHoursEndForHeldNotifications() {
        let late = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 23, minute: 30))!
        XCTAssertEqual(preferences.quietEnd(after: late), Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 26, hour: 8)))
        XCTAssertNil(preferences.quietEnd(after: now), "Noon isn't quiet")
    }

    func testAlertKeys() {
        func alert(_ kind: UsageAlert.Kind, _ level: Int) -> UsageAlert {
            UsageAlert(id: "x", provider: "claude", kind: kind, level: level, title: "", body: "", isUrgent: false)
        }
        XCTAssertEqual(alert(.threshold, 80).key, "threshold-80")
        XCTAssertEqual(alert(.lowBalance, 95).key, "lowBalance-95")
        XCTAssertEqual(alert(.bankedExpiring, 48).key, "bankedExpiring-48")
        XCTAssertEqual(alert(.reset, 0).key, "reset")
        XCTAssertEqual(alert(.bankedNew, 0).key, "bankedNew")
    }

    func testSubscriptionFollowsTheChoices() {
        XCTAssertEqual(AlertPreferences().subscribedKeys, [
            "threshold-80", "threshold-95", "runsOut", "lowBalance-80", "lowBalance-95",
            "reset", "bankedNew", "bankedExpiring-48", "bankedExpiring-6", "test",
        ])
        var few = AlertPreferences()
        few.thresholds = [95]
        few.sessionThresholds = [95]
        few.sessionRunsOut = false
        few.limitRunsOut = false
        few.lowBalance = false
        few.resets = false
        few.banked = false
        XCTAssertEqual(few.subscribedKeys, ["threshold-95", "test"], "Test alerts always come through")
        var balancesOnly = AlertPreferences()
        balancesOnly.thresholds = []
        balancesOnly.sessionThresholds = []
        balancesOnly.sessionRunsOut = false
        balancesOnly.limitRunsOut = false
        balancesOnly.resets = false
        balancesOnly.banked = false
        XCTAssertEqual(balancesOnly.subscribedKeys, ["lowBalance-80", "lowBalance-95", "test"], "Balances have their own switch")
    }

    func testBalancesFollowTheirOwnSwitchAlone() {
        var balancesOnly = preferences
        balancesOnly.thresholds = []
        let alerts = AlertRules.alerts(previous: balance(remaining: 6), current: balance(remaining: 3), preferences: balancesOnly, now: now)
        XCTAssertEqual(alerts.map(\.key), ["lowBalance-80"], "With the usage levels off, a low balance still warns")
        let usage = AlertRules.alerts(previous: reading(used: 70), current: reading(used: 97), preferences: balancesOnly, now: now)
        XCTAssertTrue(usage.isEmpty, "Usage windows follow the usage levels")
    }

    func testAHeldEightyDoesNotFollowTheNinetyFive() {
        let late = utc(2026, 9, 25, 23)
        var ledger = AlertLedger()
        ledger.process([reading(used: 70)], preferences: preferences, now: late)
        let eighty = ledger.process([reading(used: 82)], preferences: preferences, now: late)
        let ninetyFive = ledger.process([reading(used: 96)], preferences: preferences, now: late.addingTimeInterval(1800))
        XCTAssertEqual(ninetyFive.map(\.level), [95])
        XCTAssertEqual(ledger.due(preferences: preferences, now: late.addingTimeInterval(1800)).map(\.id), ninetyFive.map(\.id), "95% goes out at once, 80% waits")
        ledger.markSent(ninetyFive.map(\.id), at: late.addingTimeInterval(1800))

        let morning = utc(2026, 9, 26, 8, 5)
        XCTAssertTrue(ledger.due(preferences: preferences, now: morning).isEmpty, "The 80% held overnight would arrive after the 95%")
        ledger.process([], preferences: preferences, now: morning)
        XCTAssertFalse(ledger.pending.contains { $0.alert.id == eighty.first?.id }, "Dropped")
    }

    func testAHeldEightyDoesNotFollowTheNinetyFiveAcrossAMovedReset() throws {
        let late = utc(2026, 9, 25, 23)
        let reset = now.addingTimeInterval(2 * 86_400)
        var ledger = AlertLedger()
        ledger.process([reading(used: 70, resetsAt: reset)], preferences: preferences, now: late)
        let eighty = try XCTUnwrap(ledger.process([reading(used: 82, resetsAt: reset)], preferences: preferences, now: late).first)
        let ninetyFive = ledger.process([reading(used: 96, resetsAt: reset.addingTimeInterval(3 * 3600))], preferences: preferences, now: late.addingTimeInterval(1800))
        XCTAssertEqual(ninetyFive.map(\.level), [95])
        XCTAssertNotEqual(AlertRules.id(of: eighty, atLevel: 95), ninetyFive.first?.id, "Named by different reset times")
        ledger.markSent(ninetyFive.map(\.id), at: late.addingTimeInterval(1800))
        XCTAssertTrue(ledger.due(preferences: preferences, now: utc(2026, 9, 26, 8, 5)).isEmpty, "The 80% held overnight still doesn't follow it")
    }

    func testAHeldAlertSaysHowLongIsLeftWhenItGoesOut() throws {
        let late = utc(2026, 9, 25, 23)
        var ledger = AlertLedger()
        ledger.process([reading(used: 70)], preferences: preferences, now: late)
        let raised = try XCTUnwrap(ledger.process([reading(used: 82)], preferences: preferences, now: late).first)
        let morning = utc(2026, 9, 26, 8, 5)
        let sent = try XCTUnwrap(ledger.due(preferences: preferences, now: morning).first)
        XCTAssertEqual(sent.id, raised.id)
        let left = try XCTUnwrap(RelativeTime.resets(try XCTUnwrap(raised.resetsAt), now: morning))
        XCTAssertEqual(sent.body, left.prefix(1).uppercased() + left.dropFirst() + ".")
        XCTAssertNotEqual(sent.body, raised.body)

        let monthEnd = utc(2026, 10, 1)
        let budget = try XCTUnwrap(AlertRules.alerts(previous: spend(700, resetsAt: monthEnd), current: spend(812.5, resetsAt: monthEnd), preferences: preferences, now: now).first)
        let later = AlertRules.refreshed(budget, now: now.addingTimeInterval(3 * 86_400))
        XCTAssertEqual(later.body, "\(AmountFormat.text(812.5, unit: "usd")) of \(AmountFormat.text(1000, unit: "usd")) so far. It resets in 2d 12h.")
    }

    func testAHeldAlertTurnedOffMeanwhileIsDropped() {
        let late = utc(2026, 9, 25, 23)
        var ledger = AlertLedger()
        ledger.process([reading(used: 70)], preferences: preferences, now: late)
        ledger.process([reading(used: 82)], preferences: preferences, now: late)
        var off = preferences
        off.thresholds = [95]
        let morning = utc(2026, 9, 26, 8, 5)
        XCTAssertTrue(ledger.due(preferences: off, now: morning).isEmpty)
        ledger.process([], preferences: off, now: morning)
        XCTAssertTrue(ledger.pending.isEmpty)
    }

    func testLongQuietHoursKeepHeldAlertsUntilTheyEnd() {
        var long = preferences
        long.quietStartHour = 18
        long.quietEndHour = 16
        let evening = utc(2026, 9, 25, 19)
        var ledger = AlertLedger()
        ledger.process([reading(used: 70)], preferences: long, now: evening)
        let raised = ledger.process([reading(used: 82)], preferences: long, now: evening)
        ledger.process([], preferences: long, now: evening.addingTimeInterval(20 * 3600))
        XCTAssertEqual(ledger.pending.map(\.alert.id), raised.map(\.id), "22 quiet hours: still held after 20")
        XCTAssertEqual(ledger.due(preferences: long, now: utc(2026, 9, 26, 16, 5)).map(\.id), raised.map(\.id))
    }

    func testAResetLongAgoIsNotNews() {
        let daysAgo = now.addingTimeInterval(-3 * 86_400)
        let alerts = AlertRules.alerts(previous: reading(used: 91, resetsAt: daysAgo), current: reading(used: 2, resetsAt: now.addingTimeInterval(4 * 86_400)), preferences: preferences, now: now)
        XCTAssertFalse(alerts.contains { $0.kind == .reset }, "A device asleep for days doesn't announce a reset from then")
    }

    func testAMovedResetIsTheSameWindow() {
        let reset = now.addingTimeInterval(3 * 3600)
        let moved = AlertRules.alerts(previous: session(used: 85, resetsAt: reset), current: session(used: 86, resetsAt: reset.addingTimeInterval(3600)), preferences: preferences, now: now)
        XCTAssertFalse(moved.contains { $0.kind == .threshold || $0.kind == .reset }, "The provider moved the reset; the session goes on, already past 80%")
        let dipped = AlertRules.alerts(previous: session(used: 85, resetsAt: reset), current: session(used: 81, resetsAt: reset.addingTimeInterval(3600)), preferences: preferences, now: now)
        XCTAssertFalse(dipped.contains { $0.kind == .threshold || $0.kind == .reset }, "A small dip isn't a new window either")
        let farther = AlertRules.alerts(previous: session(used: 85, resetsAt: reset), current: session(used: 86, resetsAt: reset.addingTimeInterval(2 * 3600)), preferences: preferences, now: now)
        XCTAssertEqual(farther.map(\.level), [80], "Two hours on is more than a quarter of a session: another window")
        XCTAssertFalse(AlertRules.isSameInstance(
            before: session(used: 85, resetsAt: reset).windows[0],
            current: session(used: 4, resetsAt: reset.addingTimeInterval(5 * 3600)).windows[0],
            now: now
        ), "Use falling away means the window started over early")
    }

    func testABalanceAlertNamedByDayPointsAtTheDaysAround() throws {
        let alert = try XCTUnwrap(AlertRules.alerts(previous: balance(remaining: 6), current: balance(remaining: 3), preferences: preferences, now: now).first)
        XCTAssertEqual(alert.instanceName, "d20721")
        XCTAssertEqual(AlertRules.neighbouringDayIDs(of: alert), ["d20720", "d20722"].map { alert.id.replacingOccurrences(of: "d20721", with: $0) })
        let weekly = try XCTUnwrap(AlertRules.alerts(previous: reading(used: 70), current: reading(used: 82), preferences: preferences, now: now).first)
        XCTAssertEqual(AlertRules.neighbouringDayIDs(of: weekly), [], "A window with a reset is named by it, the same on every device")
        let fromOlderBuild = UsageAlert(id: "evt-deepseek-balance-usd-low-80-d20721", provider: "deepseek", kind: .lowBalance, level: 80, title: "", body: "", isUrgent: false)
        XCTAssertEqual(AlertRules.neighbouringDayIDs(of: fromOlderBuild), ["evt-deepseek-balance-usd-low-80-d20720", "evt-deepseek-balance-usd-low-80-d20722"])
    }

    @MainActor
    func testABalanceCrossingAnnouncedUnderTheNeighbouringDayStaysQuietOnTheMac() async throws {
        var awake = preferences
        awake.quietHours = false
        let before = try XCTUnwrap(AlertRules.alerts(previous: balance(remaining: 6), current: balance(remaining: 3), preferences: awake, now: utc(2026, 9, 25, 23, 30)).first)
        let afterMidnight = utc(2026, 9, 26, 0, 30)
        func crossing() -> (AlertLedger, [UsageAlert]) {
            var ledger = AlertLedger()
            ledger.process([balance(remaining: 18)], preferences: awake, now: afterMidnight)
            let again = ledger.process([balance(remaining: 3)], preferences: awake, now: afterMidnight)
            XCTAssertEqual(again.map(\.kind), [.lowBalance])
            XCTAssertNotEqual(again.first?.id, before.id)
            return (ledger, ledger.due(preferences: awake, now: afterMidnight))
        }
        func send(_ due: [UsageAlert], records: Set<String>) async -> AlertLedger.Delivery {
            await RelayPublisher.send(due, wentOutOnANeighbouringDay: { !records.isDisjoint(with: AlertRules.neighbouringDayIDs(of: $0)) },
                                      save: { !records.contains($0.id) }, stops: { _ in false })
        }

        var (ledger, due) = crossing()
        let delivery = await send(due, records: [before.id])
        XCTAssertEqual(delivery, AlertLedger.Delivery(saved: due.map(\.id), announced: Set(due.map(\.id))), "Not announced again under this day's name")
        XCTAssertTrue(ledger.settle(due, delivery: delivery, showsHere: true, now: afterMidnight).isEmpty, "A second crossing within a day is quiet on the Mac too")
        XCTAssertNotNil(ledger.sent[due[0].id], "And it counts as sent")

        (ledger, due) = crossing()
        let fresh = await send(due, records: [])
        XCTAssertEqual(fresh, AlertLedger.Delivery(saved: due.map(\.id), announced: []))
        XCTAssertEqual(ledger.settle(due, delivery: fresh, showsHere: true, now: afterMidnight).map(\.id), due.map(\.id))
        XCTAssertTrue(ledger.settle(due, delivery: fresh, showsHere: true, now: afterMidnight).isEmpty, "Shown here once")
    }

    func testChoicesMadeOnEachDeviceBothStay() {
        let utc = TimeZone(identifier: "UTC")!
        var base = preferences
        base.touch(now: now, timeZone: utc)
        var mac = base
        mac.quietHours = false
        mac.touch(now: now.addingTimeInterval(60), timeZone: utc)
        var phone = base
        phone.thresholds = [95]
        phone.touch(now: now.addingTimeInterval(30), timeZone: utc)

        let resolution = AlertPreferencesSync.resolve(base: base, local: mac, remote: phone)
        XCTAssertTrue(resolution.needsPublish)
        XCTAssertFalse(resolution.preferences.quietHours, "The Mac's change")
        XCTAssertEqual(resolution.preferences.thresholds, [95], "The iPhone's, made while the Mac's copy was older, isn't undone")
        XCTAssertEqual(resolution.preferences.updatedAt, now.addingTimeInterval(60))
    }

    func testSyncTakesChangesFromICloudAndSendsOnesMadeHere() {
        let utc = TimeZone(identifier: "UTC")!
        var base = preferences
        base.touch(now: now, timeZone: utc)
        var remote = base
        remote.banked = false
        remote.touch(now: now.addingTimeInterval(60), timeZone: utc)
        XCTAssertEqual(AlertPreferencesSync.resolve(base: base, local: base, remote: remote), AlertPreferencesSync.Resolution(preferences: remote, needsPublish: false), "Nothing changed here: take iCloud's")

        var local = base
        local.resets = false
        local.touch(now: now.addingTimeInterval(60), timeZone: utc)
        XCTAssertEqual(AlertPreferencesSync.resolve(base: base, local: local, remote: base), AlertPreferencesSync.Resolution(preferences: local, needsPublish: true), "Changed only here, offline say: send it")
        XCTAssertTrue(AlertPreferencesSync.resolve(base: nil, local: local, remote: nil).needsPublish)
        XCTAssertFalse(AlertPreferencesSync.resolve(base: nil, local: AlertPreferences(), remote: nil).needsPublish, "Never changed: nothing to share")

        var reloaded = base
        reloaded.updatedAt = base.updatedAt?.addingTimeInterval(0.000_000_1)
        XCTAssertFalse(AlertPreferencesSync.resolve(base: base, local: reloaded, remote: remote).needsPublish, "A saved copy's date coming back a hair off isn't a change")
    }

    func testThresholdLevelsMergeOneByOne() {
        let utc = TimeZone(identifier: "UTC")!
        var base = preferences
        base.touch(now: now, timeZone: utc)
        var phone = base
        phone.thresholds = [95]
        phone.touch(now: now.addingTimeInterval(30), timeZone: utc)
        var mac = base
        mac.thresholds = [80]
        mac.touch(now: now.addingTimeInterval(60), timeZone: utc)
        let resolution = AlertPreferencesSync.resolve(base: base, local: mac, remote: phone)
        XCTAssertTrue(resolution.needsPublish)
        XCTAssertEqual(resolution.preferences.thresholds, [], "80% turned off on the iPhone and 95% on the Mac: both stay off")

        var fewer = base
        fewer.thresholds = [95]
        var added = fewer
        added.thresholds = [80, 95]
        added.touch(now: now.addingTimeInterval(30), timeZone: utc)
        var removed = fewer
        removed.thresholds = []
        removed.touch(now: now.addingTimeInterval(60), timeZone: utc)
        XCTAssertEqual(AlertPreferencesSync.resolve(base: fewer, local: removed, remote: added).preferences.thresholds, [80], "80% added there, 95% removed here")
    }

    func testACopyDatedBeforeTheBaseIsStillTaken() {
        let utc = TimeZone(identifier: "UTC")!
        var base = preferences
        base.touch(now: now.addingTimeInterval(60), timeZone: utc)
        var behind = base
        behind.resets = false
        behind.updatedAt = now
        XCTAssertEqual(AlertPreferencesSync.resolve(base: base, local: base, remote: behind), AlertPreferencesSync.Resolution(preferences: behind, needsPublish: false), "Taken")

        var changed = base
        changed.banked = false
        changed.touch(now: now.addingTimeInterval(120), timeZone: utc)
        let merged = AlertPreferencesSync.resolve(base: base, local: changed, remote: behind)
        XCTAssertTrue(merged.needsPublish)
        XCTAssertFalse(merged.preferences.resets, "Its change")
        XCTAssertFalse(merged.preferences.banked, "And this one's")
    }

    func testChoicesSentAreNeverDatedBeforeTheCopyTheyBuildOn() {
        let utc = TimeZone(identifier: "UTC")!
        var base = preferences
        base.touch(now: now.addingTimeInterval(600), timeZone: utc)
        var local = base
        local.quietHours = false
        local.touch(now: now, timeZone: utc)
        let resolution = AlertPreferencesSync.resolve(base: base, local: local, remote: base)
        XCTAssertTrue(resolution.needsPublish)
        XCTAssertFalse(resolution.preferences.quietHours)
        XCTAssertEqual(resolution.preferences.updatedAt, base.updatedAt, "Otherwise the other device would take it for an older copy")
        XCTAssertEqual(AlertPreferencesSync.resolve(base: base, local: base, remote: resolution.preferences).preferences, resolution.preferences, "It takes it")
    }

    func testADeviceNewToSyncingKeepsChoicesOnlyTheSharedCopyKnows() throws {
        let remote = try RelayEnvelope.decoder.decode(AlertPreferences.self, from: Data(#"{"thresholds":[95],"digest":{"hour":9},"updatedAt":1790000000}"#.utf8))
        var local = preferences
        local.resets = false
        local.touch(now: Date(timeIntervalSince1970: 1_790_000_600), timeZone: TimeZone(identifier: "UTC")!)
        let resolution = AlertPreferencesSync.resolve(base: nil, local: local, remote: remote)
        XCTAssertTrue(resolution.needsPublish)
        XCTAssertFalse(resolution.preferences.resets, "The newer copy's choices")
        XCTAssertEqual(resolution.preferences.thresholds, [80, 95])
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: RelayEnvelope.encoder.encode(resolution.preferences)) as? [String: Any])
        XCTAssertNotNil(written["digest"], "A choice from a newer Tokenroom stays")
    }

    func testChoicesANewerVersionAddedSurviveBeingSavedHere() throws {
        let saved = Data(#"{"thresholds":[95],"digest":{"hour":9,"days":[1,5]},"quietHours":false}"#.utf8)
        var preferences = try RelayEnvelope.decoder.decode(AlertPreferences.self, from: saved)
        preferences.resets = false
        let written = try RelayEnvelope.encoder.encode(preferences)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let digest = try XCTUnwrap(object["digest"] as? [String: Any])
        XCTAssertEqual(digest["hour"] as? Int, 9, "A choice this build doesn't know goes back as it came")
        XCTAssertEqual(digest["days"] as? [Int], [1, 5])
        XCTAssertEqual(object["resets"] as? Bool, false)
        XCTAssertEqual(try RelayEnvelope.decoder.decode(AlertPreferences.self, from: written), preferences)
    }

    func testEveryAlertTheRulesRaiseIsSubscribedByDefault() {
        let soon = BankedResets(available: 1, expiries: [now.addingTimeInterval(5 * 3600)])
        let later = BankedResets(available: 1, expiries: [now.addingTimeInterval(40 * 3600)])
        let steps: [(RelayProvider, RelayProvider)] = [
            (reading(used: 70), reading(used: 82)),
            (reading(used: 70), reading(used: 97)),
            (reading(used: 91, resetsAt: now.addingTimeInterval(-60)), reading(used: 2, resetsAt: now.addingTimeInterval(7 * 86_400))),
            (reading(used: 10, banked: BankedResets(available: 0)), reading(used: 10, banked: soon)),
            (reading(used: 10, banked: later), reading(used: 10, banked: later)),
            (balance(remaining: 6), balance(remaining: 3)),
            (balance(remaining: 6), balance(remaining: 0.5)),
            (session(used: 55, resetsAt: now.addingTimeInterval(2.5 * 3600 + 600)), session(used: 60, resetsAt: now.addingTimeInterval(2.5 * 3600))),
        ]
        var raised: [UsageAlert] = []
        for (previous, current) in steps {
            raised += AlertRules.alerts(previous: previous, current: current, preferences: preferences, now: now)
        }
        XCTAssertEqual(Set(raised.map(\.kind)), [.threshold, .reset, .bankedNew, .bankedExpiring, .lowBalance, .runsOut])
        let subscribed = Set(AlertPreferences().subscribedKeys)
        for alert in raised {
            XCTAssertTrue(subscribed.contains(alert.key), "\(alert.key) would never reach the iPhone")
        }
        XCTAssertEqual(Set(raised.map(\.key)), subscribed.subtracting(["test"]), "Nothing subscribed that can't be raised")
        var everything = AlertPreferences()
        everything.thresholds = AlertPreferences.supportedThresholds
        everything.lowBalance = true
        for alert in raised {
            XCTAssertFalse(everything.subscribedKeys.contains(alert.shownKey), "An alert an iPhone showed itself never comes back to it as a push")
        }
    }

    @MainActor
    private func mac(_ choices: AlertPreferences, in zone: TimeZone, sharedBefore: Bool) throws -> QuotaStore {
        let (suite, defaults) = TestDefaults.make(owner: "\(Self.self)", index: 0)
        addTeardownBlock { TestDefaults.remove(suite) }
        if sharedBefore {
            defaults.set(try RelayEnvelope.encoder.encode(choices), forKey: RelayPublisher.Keys.preferencesBase)
        }
        let settings = AppSettings(defaults: defaults)
        settings.alertPreferences = choices
        let store = QuotaStore(settings: settings, clients: [], cache: SnapshotCache(directory: try makeFolder()),
                               relay: sharedBefore ? RelayPublisher(defaults: defaults, containerIdentifier: nil) : nil)
        store.currentTimeZone = { zone }
        return store
    }

    @MainActor
    func testAMacOnItsOwnTakesItsNewTimeZoneForQuietHours() async throws {
        let lisbon = try XCTUnwrap(TimeZone(identifier: "Europe/Lisbon"))
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var choices = preferences
        choices.timeZoneID = lisbon.identifier
        choices.quietHours = false
        choices.updatedAt = now.addingTimeInterval(-86_400)
        let store = try mac(choices, in: lisbon, sharedBefore: true)
        _ = await store.currentAlertPreferences()
        XCTAssertEqual(store.settings.followedTimeZone, lisbon.identifier)

        store.currentTimeZone = { newYork }
        let moved = await store.currentAlertPreferences()
        XCTAssertEqual(moved.timeZoneID, newYork.identifier)
        XCTAssertEqual(moved.updatedAt, choices.updatedAt)
        let shared = AlertPreferencesSync.resolve(base: choices, local: moved, remote: choices)
        XCTAssertTrue(shared.needsPublish, "Shared, like a choice made here")
        XCTAssertEqual(shared.preferences.timeZoneID, newYork.identifier)

        store.updateAlertPreferences({ $0.quietHours = true }, now: now)
        let quiet = store.settings.alertPreferences
        XCTAssertEqual(quiet.timeZoneID, newYork.identifier)
        XCTAssertTrue(quiet.isQuiet(at: utc(2026, 9, 26, 3)), "23:00 in New York")
        XCTAssertFalse(quiet.isQuiet(at: utc(2026, 9, 25, 22)), "18:00 in New York, though 23:00 in Lisbon")
    }

    @MainActor
    func testAChoiceChangedOnAMacKeepsTheIPhonesTimeZone() async throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var shared = preferences
        shared.timeZoneID = tokyo.identifier
        shared.updatedAt = now
        let store = try mac(shared, in: newYork, sharedBefore: true)
        store.settings.followedTimeZone = newYork.identifier
        let refreshed = await store.currentAlertPreferences()
        XCTAssertEqual(refreshed.timeZoneID, tokyo.identifier, "This Mac's zone hasn't changed")

        store.updateAlertPreferences({ $0.resets = false }, now: now.addingTimeInterval(60))
        let changed = store.settings.alertPreferences
        XCTAssertFalse(changed.resets)
        XCTAssertEqual(changed.updatedAt, now.addingTimeInterval(60))
        XCTAssertEqual(changed.timeZoneID, tokyo.identifier, "Quiet hours stay the iPhone's night")
        let resolution = AlertPreferencesSync.resolve(base: shared, local: changed, remote: shared)
        XCTAssertTrue(resolution.needsPublish)
        XCTAssertEqual(resolution.preferences.timeZoneID, tokyo.identifier, "And so does the shared copy")
        let later = await store.currentAlertPreferences()
        XCTAssertEqual(later.timeZoneID, tokyo.identifier, "And the next refresh")
    }

    @MainActor
    func testAMacsFirstLaunchDoesNotOverwriteTheSharedTimeZone() async throws {
        let lisbon = try XCTUnwrap(TimeZone(identifier: "Europe/Lisbon"))
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var shared = preferences
        shared.timeZoneID = tokyo.identifier
        shared.updatedAt = now
        let store = try mac(shared, in: newYork, sharedBefore: true)
        XCTAssertNil(store.settings.followedTimeZone)
        let launched = await store.currentAlertPreferences()
        XCTAssertEqual(launched.timeZoneID, tokyo.identifier, "Launching doesn't undo the iPhone's zone")
        XCTAssertEqual(store.settings.followedTimeZone, newYork.identifier, "Noted, so a later move is followed")

        var own = preferences
        own.timeZoneID = lisbon.identifier
        let alone = try mac(own, in: newYork, sharedBefore: false)
        let first = await alone.currentAlertPreferences()
        XCTAssertEqual(first.timeZoneID, newYork.identifier)
    }

    func testTheCopyChangedLastWins() {
        var mac = AlertPreferences()
        mac.touch(now: now, timeZone: TimeZone(identifier: "Europe/Madrid")!)
        XCTAssertEqual(mac.updatedAt, now)
        XCTAssertEqual(mac.timeZoneID, "Europe/Madrid", "Quiet hours follow the device that set them")

        var phone = AlertPreferences()
        phone.quietHours = false
        phone.touch(now: now.addingTimeInterval(60), timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(AlertPreferences.newest(phone, mac), phone, "A newer shared copy wins")
        XCTAssertEqual(AlertPreferences.newest(mac, phone), phone, "A newer local copy wins")
        XCTAssertEqual(AlertPreferences.newest(nil, mac), mac, "Nothing shared yet")

        var undated = AlertPreferences()
        undated.thresholds = [95]
        XCTAssertEqual(AlertPreferences.newest(undated, mac), mac, "Never changed counts as oldest")
        XCTAssertEqual(AlertPreferences.newest(mac, undated), mac)
        XCTAssertEqual(AlertPreferences.newest(undated, AlertPreferences()), undated, "On a tie the shared copy wins")
        var sameMoment = phone
        sameMoment.banked = false
        XCTAssertEqual(AlertPreferences.newest(sameMoment, phone), sameMoment)
    }

    @MainActor
    func testPositionalToNamedWindowIDMigrationPreservesHistoryAndPreventsDuplicateAlerts() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let weekReset = now.addingTimeInterval(5 * 86_400)
        let sessionReset = now.addingTimeInterval(3 * 3_600)

        let historyDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: historyDir) }

        var oldFableHistory = UsageHistory(endingAt: now.addingTimeInterval(-3_600))
        oldFableHistory.record(30, at: now.addingTimeInterval(-3 * 3_600))
        oldFableHistory.record(50, at: now.addingTimeInterval(-2 * 3_600))
        oldFableHistory.record(82, at: now.addingTimeInterval(-3_600))
        oldFableHistory.windowResetsAt = weekReset

        var oldSparkHistory = UsageHistory(endingAt: now.addingTimeInterval(-3_600))
        oldSparkHistory.record(25, at: now.addingTimeInterval(-2 * 3_600))
        oldSparkHistory.record(85, at: now.addingTimeInterval(-3_600))
        oldSparkHistory.windowResetsAt = sessionReset

        let legacyWeeks: [String: UsageHistory] = [
            "claude/limit-0": oldFableHistory,
            "openai/extra-0": oldSparkHistory,
        ]
        try RelayEnvelope.encoder.encode(legacyWeeks).write(to: historyDir.appendingPathComponent(HistoryStore.fileName))

        let history = HistoryStore(directory: historyDir)
        let newClaudeSnap = QuotaSnapshot(
            provider: .claude,
            usedPercent: 40,
            resetsAt: weekReset,
            fetchedAt: now,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 40, resetsAt: weekReset, windowSeconds: 7 * 86_400),
                QuotaWindow(id: "limit-fable", kind: .weekly, title: "Fable weekly", usedPercent: 84, resetsAt: weekReset, windowSeconds: 7 * 86_400),
            ]
        )
        let newOpenAISnap = QuotaSnapshot(
            provider: .openai,
            usedPercent: 30,
            resetsAt: weekReset,
            fetchedAt: now,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 30, resetsAt: weekReset, windowSeconds: 7 * 86_400),
                QuotaWindow(id: "extra-spark", kind: .session, title: "Spark", usedPercent: 96, resetsAt: sessionReset, windowSeconds: 5 * 3_600),
            ]
        )
        history.record(newClaudeSnap, now: now)
        history.record(newOpenAISnap, now: now)

        let claudeWeeks = history.weeks(for: .claude)
        XCTAssertNil(claudeWeeks["limit-0"])
        XCTAssertEqual(claudeWeeks["limit-fable"]?.points.count, 4)
        let openAIWeeks = history.weeks(for: .openai)
        XCTAssertNil(openAIWeeks["extra-0"])
        XCTAssertEqual(openAIWeeks["extra-spark"]?.points.count, 3)

        var preferences = AlertPreferences()
        preferences.quietHours = false
        let oldClaude = RelayProvider(
            provider: .claude,
            status: .live(QuotaSnapshot(
                provider: .claude,
                usedPercent: 40,
                resetsAt: weekReset,
                fetchedAt: now.addingTimeInterval(-600),
                primaryTitle: "Weekly",
                windows: [
                    QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 40, resetsAt: weekReset, windowSeconds: 7 * 86_400),
                    QuotaWindow(id: "limit-0", kind: .weekly, title: "Fable weekly", usedPercent: 82, resetsAt: weekReset, windowSeconds: 7 * 86_400),
                ]
            )),
            checkedAt: now.addingTimeInterval(-600)
        )
        let oldOpenAI = RelayProvider(
            provider: .openai,
            status: .live(QuotaSnapshot(
                provider: .openai,
                usedPercent: 30,
                resetsAt: weekReset,
                fetchedAt: now.addingTimeInterval(-600),
                primaryTitle: "Weekly",
                windows: [
                    QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 30, resetsAt: weekReset, windowSeconds: 7 * 86_400),
                    QuotaWindow(id: "extra-0", kind: .session, title: "Spark", usedPercent: 85, resetsAt: sessionReset, windowSeconds: 5 * 3_600),
                ]
            )),
            checkedAt: now.addingTimeInterval(-600)
        )
        let newClaude = RelayProvider(provider: .claude, status: .live(newClaudeSnap), checkedAt: now)
        let newOpenAI = RelayProvider(provider: .openai, status: .live(newOpenAISnap), checkedAt: now)

        let directAlerts = AlertRules.alerts(previous: oldClaude, current: newClaude, preferences: preferences, now: now)
        XCTAssertFalse(directAlerts.contains { $0.kind == .threshold }, "Migrated limit-fable at 84% after limit-0 at 82% must not fire a repeat threshold alert")

        var ledger = AlertLedger()
        var calmClaude = oldClaude
        calmClaude.windows[1].used = 40
        var calmOpenAI = oldOpenAI
        calmOpenAI.windows[1].used = 40
        _ = ledger.process([calmClaude, calmOpenAI], preferences: preferences, now: now.addingTimeInterval(-1800))

        let preUpdateThreshold = ledger.process([oldClaude, oldOpenAI], preferences: preferences, now: now.addingTimeInterval(-1200))
        XCTAssertEqual(preUpdateThreshold.filter { $0.provider == "claude" && $0.window == "limit-0" && $0.kind == .threshold }.map(\.level), [80])
        XCTAssertEqual(preUpdateThreshold.filter { $0.provider == "openai" && $0.window == "extra-0" && $0.kind == .threshold }.map(\.level), [80])
        ledger.markSent(preUpdateThreshold.filter { $0.provider == "claude" }.map(\.id), at: now.addingTimeInterval(-1200))

        var preUpdateClaudeRunsOut = oldClaude
        preUpdateClaudeRunsOut.windows[1].used = 83
        let preUpdateRunOut = ledger.process([preUpdateClaudeRunsOut], preferences: preferences, now: now.addingTimeInterval(-600))
        XCTAssertEqual(preUpdateRunOut.filter { $0.provider == "claude" && $0.window == "limit-0" && $0.kind == .runsOut }.count, 1)
        ledger.markSent(preUpdateRunOut.map(\.id), at: now.addingTimeInterval(-600))

        let postUpdateAlerts = ledger.process([newClaude, newOpenAI], preferences: preferences, now: now)
        XCTAssertFalse(postUpdateAlerts.contains { $0.provider == "claude" && $0.kind == .threshold && $0.level == 80 })
        XCTAssertFalse(postUpdateAlerts.contains { $0.provider == "claude" && $0.kind == .runsOut })
        XCTAssertEqual(postUpdateAlerts.filter { $0.provider == "openai" && $0.window == "extra-spark" }.map(\.level), [95])
        XCTAssertFalse(ledger.lastSeen["claude"]?.windows.contains { $0.id == "limit-0" } ?? true)
        XCTAssertEqual(ledger.due(preferences: preferences, now: now).filter { $0.provider == "openai" }.map(\.level), [95], "New 95% alert supersedes old pending 80% alert")
    }

    @MainActor
    func testAmbiguousLegacyDynamicHistoryDoesNotCarryOverToAnotherClaudeModel() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let weekReset = now.addingTimeInterval(2 * 86_400)

        func makeWeek(_ values: [Double], resetsAt: Date?) -> UsageHistory {
            var week = UsageHistory(endingAt: now.addingTimeInterval(-3_600))
            for (index, value) in values.enumerated() {
                let offset = Double(values.count - index) * 3_600
                week.record(value, at: now.addingTimeInterval(-offset))
            }
            week.windowResetsAt = resetsAt
            return week
        }

        func makeStore(_ initial: [String: UsageHistory]) throws -> HistoryStore {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
            try RelayEnvelope.encoder.encode(initial).write(to: dir.appendingPathComponent(HistoryStore.fileName))
            return HistoryStore(directory: dir)
        }

        let missingOneStore = try makeStore([
            "claude/limit-0": makeWeek([10, 10, 10, 10, 10], resetsAt: weekReset),
            "claude/limit-1": makeWeek([60, 60, 60, 60, 60], resetsAt: weekReset),
        ])
        let onlyFable = QuotaSnapshot(
            provider: .claude,
            usedPercent: 60,
            resetsAt: weekReset,
            fetchedAt: now,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 40, resetsAt: weekReset, windowSeconds: 7 * 86_400),
                QuotaWindow(id: "limit-fable", kind: .weekly, title: "Fable weekly", usedPercent: 60, resetsAt: weekReset, windowSeconds: 7 * 86_400),
            ]
        )
        missingOneStore.record(onlyFable, now: now)
        let fableWeek = missingOneStore.weeks(for: .claude)["limit-fable"]
        XCTAssertEqual(fableWeek?.points.map(\.used), [60], "Ambiguous legacy limit-0 must not be handed to limit-fable")
        let fableRelay = RelayWindow(id: "limit-fable", kind: "weekly", title: "Fable weekly", used: 60, resetsAt: weekReset, periodSec: 7 * 86_400)
        XCTAssertEqual(UsageRanking.pace(for: fableRelay, isStale: false, history: fableWeek, now: now)?.severity ?? .none, .none)

        let reorderedStore = try makeStore([
            "claude/limit-0": makeWeek([10, 10, 10], resetsAt: weekReset),
            "claude/limit-1": makeWeek([60, 60, 60], resetsAt: weekReset),
        ])
        let reorderedSnap = QuotaSnapshot(
            provider: .claude,
            usedPercent: 60,
            resetsAt: weekReset,
            fetchedAt: now,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "limit-fable", kind: .weekly, title: "Fable weekly", usedPercent: 60, resetsAt: weekReset, windowSeconds: 7 * 86_400),
                QuotaWindow(id: "limit-opus", kind: .weekly, title: "Opus weekly", usedPercent: 10, resetsAt: weekReset, windowSeconds: 7 * 86_400),
            ]
        )
        reorderedStore.record(reorderedSnap, now: now)
        XCTAssertEqual(reorderedStore.weeks(for: .claude)["limit-fable"]?.points.map(\.used), [60])
        XCTAssertEqual(reorderedStore.weeks(for: .claude)["limit-opus"]?.points.map(\.used), [10])

        let oneOldTwoNewStore = try makeStore([
            "claude/limit-0": makeWeek([10, 10, 10], resetsAt: weekReset),
        ])
        oneOldTwoNewStore.record(reorderedSnap, now: now)
        XCTAssertEqual(oneOldTwoNewStore.weeks(for: .claude)["limit-fable"]?.points.map(\.used), [60])
        XCTAssertEqual(oneOldTwoNewStore.weeks(for: .claude)["limit-opus"]?.points.map(\.used), [10])

        let laterHaikuSnap = QuotaSnapshot(
            provider: .claude,
            usedPercent: 25,
            resetsAt: weekReset,
            fetchedAt: now.addingTimeInterval(3_600),
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "limit-haiku", kind: .weekly, title: "Haiku weekly", usedPercent: 25, resetsAt: nil, windowSeconds: 7 * 86_400),
            ]
        )
        oneOldTwoNewStore.record(laterHaikuSnap, now: now.addingTimeInterval(3_600))
        XCTAssertEqual(oneOldTwoNewStore.weeks(for: .claude)["limit-haiku"]?.points.map(\.used), [25], "Leftover legacy key must not migrate after named keys already exist")

        let distinctResetsStore = try makeStore([
            "claude/limit-0": makeWeek([10, 15], resetsAt: weekReset),
            "claude/limit-1": makeWeek([50, 55], resetsAt: weekReset.addingTimeInterval(86_400)),
        ])
        let distinctSnap = QuotaSnapshot(
            provider: .claude,
            usedPercent: 60,
            resetsAt: weekReset,
            fetchedAt: now,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "limit-fable", kind: .weekly, title: "Fable weekly", usedPercent: 60, resetsAt: weekReset.addingTimeInterval(86_400), windowSeconds: 7 * 86_400),
                QuotaWindow(id: "limit-opus", kind: .weekly, title: "Opus weekly", usedPercent: 20, resetsAt: weekReset, windowSeconds: 7 * 86_400),
            ]
        )
        distinctResetsStore.record(distinctSnap, now: now)
        XCTAssertEqual(distinctResetsStore.weeks(for: .claude)["limit-fable"]?.points.map(\.used), [50, 55, 60])
        XCTAssertEqual(distinctResetsStore.weeks(for: .claude)["limit-opus"]?.points.map(\.used), [10, 15, 20])

        let rolloverStore = try makeStore([
            "claude/limit-0": makeWeek([40, 45], resetsAt: now.addingTimeInterval(-3_600)),
        ])
        rolloverStore.record(onlyFable, now: now)
        XCTAssertEqual(rolloverStore.weeks(for: .claude)["limit-fable"]?.points.map(\.used), [40, 45, 60])
    }

    @MainActor
    func testLegacyDynamicHistoryDoesNotRenameWhenFutureResetDisagrees() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var oldOpus = UsageHistory(endingAt: now.addingTimeInterval(-3_600))
        oldOpus.record(90, at: now.addingTimeInterval(-3_600))
        oldOpus.windowResetsAt = now.addingTimeInterval(5 * 86_400)

        var weeks: [String: UsageHistory] = ["claude/limit-0": oldOpus]
        let sonnet = QuotaSnapshot(
            provider: .claude,
            usedPercent: 40,
            resetsAt: now.addingTimeInterval(5 * 86_400),
            fetchedAt: now,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 40, resetsAt: now.addingTimeInterval(5 * 86_400), windowSeconds: 7 * 86_400),
                QuotaWindow(id: "limit-sonnet", kind: .weekly, title: "Sonnet weekly", usedPercent: 5, resetsAt: now.addingTimeInterval(2 * 86_400), windowSeconds: 7 * 86_400),
            ]
        )
        _ = HistoryStore.fold(sonnet, into: &weeks, now: now)
        XCTAssertEqual(weeks["claude/limit-sonnet"]?.points.map(\.used), [5])
        XCTAssertEqual(weeks["claude/limit-0"]?.points.map(\.used), [90])
    }

    @MainActor
    func testDevinWeeklyToUsageMigrationKeepsHistoryAlertMemoryAndWindowLink() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(2 * 86_400 + 20 * 60)

        var oldWeek = UsageHistory(endingAt: now.addingTimeInterval(-3_600))
        for hour in 1...48 {
            oldWeek.record(Double(min(85, 20 + hour)), at: now.addingTimeInterval(-Double(49 - hour) * 3_600))
        }
        oldWeek.windowResetsAt = reset
        var weeks: [String: UsageHistory] = ["devin/weekly": oldWeek]
        let currentSnap = QuotaSnapshot(
            provider: .devin,
            usedPercent: 90,
            resetsAt: reset,
            fetchedAt: now,
            primaryTitle: "Usage",
            windows: [QuotaWindow(id: "usage", kind: .pool, title: "Usage", usedPercent: 90, resetsAt: reset)]
        )
        XCTAssertTrue(HistoryStore.fold(currentSnap, into: &weeks, now: now))
        XCTAssertNil(weeks["devin/weekly"])
        XCTAssertEqual(weeks["devin/usage"]?.points.count, 49)

        var priorUsage = UsageHistory(endingAt: now.addingTimeInterval(-72 * 3_600))
        priorUsage.record(95, at: now.addingTimeInterval(-72 * 3_600))
        var mergedWeeks: [String: UsageHistory] = ["devin/weekly": oldWeek, "devin/usage": priorUsage]
        XCTAssertTrue(HistoryStore.fold(currentSnap, into: &mergedWeeks, now: now))
        XCTAssertNil(mergedWeeks["devin/weekly"])
        XCTAssertEqual(mergedWeeks["devin/usage"]?.points.count, 50)

        func devin(id: String, kind: String, used: Double, checked: Date) -> RelayProvider {
            let window = RelayWindow(
                id: id,
                kind: kind,
                title: id == "weekly" ? "Weekly" : "Usage",
                used: used,
                resetsAt: reset,
                periodSec: kind == "weekly" ? 7 * 86_400 : nil
            )
            return RelayProvider(
                id: Provider.devin.rawValue,
                name: Provider.devin.displayName,
                shortName: Provider.devin.shortName,
                monogram: Provider.devin.monogram,
                tint: Provider.devin.tintHex,
                state: "live",
                message: nil,
                checkedAt: checked,
                fetchedAt: checked,
                plan: "Pro",
                primaryWindowID: id,
                windows: [window]
            )
        }

        var prefs = AlertPreferences()
        prefs.quietHours = false

        for (beforeUsed, afterUsed, expectedLevel) in [(85.0, 95.0, 95), (40.0, 95.0, 95), (40.0, 100.0, 95), (85.0, 100.0, 95)] {
            var ledger = AlertLedger()
            _ = ledger.process([devin(id: "weekly", kind: "weekly", used: beforeUsed, checked: now.addingTimeInterval(-60))], preferences: prefs, now: now.addingTimeInterval(-60))
            let raised = ledger.process([devin(id: "usage", kind: "pool", used: afterUsed, checked: now)], preferences: prefs, now: now)
            XCTAssertEqual(raised.filter { $0.kind == .threshold }.map(\.level), [expectedLevel], "\(beforeUsed)->\(afterUsed)")
            XCTAssertEqual(raised.first?.window, "usage")
            let repeatPass = ledger.process([devin(id: "usage", kind: "pool", used: afterUsed, checked: now.addingTimeInterval(60))], preferences: prefs, now: now.addingTimeInterval(60))
            XCTAssertTrue(repeatPass.isEmpty)
        }

        var quietPrefs = AlertPreferences()
        quietPrefs.quietHours = true
        quietPrefs.quietStartHour = 0
        quietPrefs.quietEndHour = 23
        quietPrefs.timeZoneID = "UTC"
        var quietLedger = AlertLedger()
        _ = quietLedger.process([devin(id: "weekly", kind: "weekly", used: 40, checked: now.addingTimeInterval(-120))], preferences: quietPrefs, now: now.addingTimeInterval(-120))
        let crossed80 = quietLedger.process([devin(id: "weekly", kind: "weekly", used: 85, checked: now.addingTimeInterval(-60))], preferences: quietPrefs, now: now.addingTimeInterval(-60))
        XCTAssertEqual(crossed80.map(\.level), [80])
        let stayedAbove80 = quietLedger.process([devin(id: "usage", kind: "pool", used: 86, checked: now)], preferences: prefs, now: now)
        XCTAssertTrue(stayedAbove80.isEmpty, "Migrated 85% -> 86% must not raise a repeated 80% alert")
        let crossed95 = quietLedger.process([devin(id: "usage", kind: "pool", used: 96, checked: now.addingTimeInterval(60))], preferences: prefs, now: now.addingTimeInterval(60))
        XCTAssertEqual(crossed95.map(\.level), [95])
        XCTAssertEqual(quietLedger.due(preferences: prefs, now: now.addingTimeInterval(60)).map(\.level), [95], "New 95% alert must supersede migrated pending 80% alert even when bucket rounding changed")
        XCTAssertFalse(quietLedger.sent.keys.contains { $0.hasPrefix("evt-devin-weekly-") })

        var sentLedger = AlertLedger()
        _ = sentLedger.process([devin(id: "weekly", kind: "weekly", used: 40, checked: now.addingTimeInterval(-120))], preferences: prefs, now: now.addingTimeInterval(-120))
        let sent80 = sentLedger.process([devin(id: "weekly", kind: "weekly", used: 85, checked: now.addingTimeInterval(-60))], preferences: prefs, now: now.addingTimeInterval(-60))
        sentLedger.markSent(sent80.map(\.id), at: now.addingTimeInterval(-60))
        let afterUpdate = sentLedger.process([devin(id: "usage", kind: "pool", used: 87, checked: now)], preferences: prefs, now: now)
        XCTAssertTrue(afterUpdate.isEmpty)
        XCTAssertFalse(sentLedger.sent.keys.contains { $0.hasPrefix("evt-devin-weekly-") })
        XCTAssertFalse(sentLedger.levelsSent.keys.contains { $0.hasPrefix("devin/weekly/") })
        XCTAssertTrue(sentLedger.levelsSent["devin/usage/threshold"]?.level == 80)

        let usageProvider = devin(id: "usage", kind: "pool", used: 95, checked: now)
        XCTAssertEqual(usageProvider.linkedWindow(providerID: Provider.devin.rawValue, windowID: "weekly")?.id, "usage")
        XCTAssertEqual([usageProvider].reading(for: Provider.devin.rawValue, windowID: "weekly", provider: \.self)?.id, Provider.devin.rawValue)
        XCTAssertEqual(usageProvider.window(configured: "weekly")?.id, "usage")

        let regularProvider = devin(id: "weekly", kind: "weekly", used: 50, checked: now)
        XCTAssertEqual(regularProvider.linkedWindow(providerID: Provider.devin.rawValue, windowID: "weekly")?.id, "weekly")
    }
}
