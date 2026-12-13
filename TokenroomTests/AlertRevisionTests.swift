import XCTest
@testable import Tokenroom

final class AlertRevisionTests: XCTestCase {
    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
    private var folders: [URL] = []

    private var preferences: AlertPreferences {
        var result = AlertPreferences()
        result.timeZoneID = "UTC"
        return result
    }

    private var awakePreferences: AlertPreferences {
        var result = preferences
        result.quietHours = false
        return result
    }

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        Calendar.gregorianUTC.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func weekly(
        id: String,
        name: String = "Provider",
        used: Double,
        resetsAt: Date? = nil,
        state: String = "live",
        at: Date? = nil
    ) -> RelayProvider {
        let checked = at ?? now
        return RelayProvider(
            id: id,
            name: name,
            shortName: name,
            monogram: "P",
            tint: "#10A37F",
            state: state,
            checkedAt: checked,
            fetchedAt: checked,
            primaryWindowID: "weekly",
            windows: [RelayWindow(
                id: "weekly",
                kind: "weekly",
                title: "Weekly",
                used: used,
                resetsAt: resetsAt ?? checked.addingTimeInterval(2 * 86_400),
                periodSec: 7 * 86_400
            )]
        )
    }

    private func session(
        id: String,
        name: String = "Provider",
        used: Double,
        resetsAt: Date,
        state: String = "live",
        runsOutIn: TimeInterval? = nil,
        at: Date
    ) -> RelayProvider {
        RelayProvider(
            id: id,
            name: name,
            shortName: name,
            monogram: "P",
            tint: "#10A37F",
            state: state,
            checkedAt: at,
            fetchedAt: at,
            primaryWindowID: "session",
            windows: [RelayWindow(
                id: "session",
                kind: "session",
                title: "Session",
                used: used,
                resetsAt: resetsAt,
                periodSec: 5 * 3600,
                pace: runsOutIn.map { RelayPace(runsOutAt: at.addingTimeInterval($0)) }
            )]
        )
    }

    private func balance(id: String = "deepseek", remaining: Double, reference: Double = 20, at: Date? = nil) -> RelayProvider {
        let checked = at ?? now
        return RelayProvider(
            id: id,
            name: "DeepSeek",
            shortName: "DeepSeek",
            monogram: "DS",
            tint: "#4D6BFE",
            state: "live",
            checkedAt: checked,
            fetchedAt: checked,
            primaryWindowID: "balance-usd",
            windows: [RelayWindow(
                id: "balance-usd",
                kind: "pool",
                title: "Balance",
                used: (1 - remaining / reference) * 100,
                resetsAt: nil,
                amount: QuotaAmount(used: reference - remaining, limit: reference, remaining: remaining, unit: "usd"),
                metered: true
            )]
        )
    }

    func testQuietHoursReplacementDiscardsAffectedPendingAndPreservesSibling() {
        let late = utc(2026, 9, 25, 23)
        let morning = utc(2026, 9, 26, 8, 5)
        let reset = utc(2026, 9, 28, 12)
        var ledger = AlertLedger()

        ledger.process([
            weekly(id: "openai", name: "Codex", used: 70, resetsAt: reset, at: late),
            weekly(id: "claude", name: "Claude", used: 70, resetsAt: reset, at: late)
        ], preferences: preferences, now: late)
        let raised = ledger.process([
            weekly(id: "openai", name: "Codex", used: 82, resetsAt: reset, at: late),
            weekly(id: "claude", name: "Claude", used: 84, resetsAt: reset, at: late)
        ], preferences: preferences, now: late)
        XCTAssertEqual(Set(raised.map(\.provider)), ["openai", "claude"])
        XCTAssertTrue(ledger.due(preferences: preferences, now: late).isEmpty)

        let rev = UUID()
        ledger.useCredentialRevisions(["openai": rev])
        XCTAssertEqual(ledger.credentialRevisions, ["openai": rev])
        XCTAssertNil(ledger.lastSeen["openai"])
        XCTAssertNotNil(ledger.lastSeen["claude"])
        XCTAssertEqual(ledger.pending.map(\.alert.provider), ["claude"])

        let due = ledger.due(preferences: preferences, now: morning)
        XCTAssertEqual(due.map(\.provider), ["claude"])
    }

    func testRelaunchPersistenceLegacyAndCorruptRevisions() throws {
        let folder = try makeFolder()
        let late = utc(2026, 9, 25, 23)
        let morning = utc(2026, 9, 26, 8, 5)
        let reset = utc(2026, 9, 28, 12)

        try Data(#"{"lastSeen":{},"sent":{"evt-openai-weekly-80-2983896":1790337600},"shownHere":{"evt-openai-weekly-80-2983896":1790337600}}"#.utf8)
            .write(to: folder.appendingPathComponent(AlertLedger.fileName))
        var legacy = AlertLedger.load(from: folder)
        XCTAssertNil(legacy.credentialRevisions)
        legacy.useCredentialRevisions([:])
        XCTAssertNil(legacy.credentialRevisions)
        XCTAssertEqual(legacy.sent.count, 1)
        XCTAssertEqual(legacy.shownHere.count, 1)

        var ledger = AlertLedger()
        let revOpenAI = UUID()
        let revCursor = UUID()
        ledger.useCredentialRevisions(["openai": revOpenAI, "cursor": revCursor])
        ledger.process([
            weekly(id: "openai", name: "Codex", used: 70, resetsAt: reset, at: late),
            weekly(id: "cursor", name: "Cursor", used: 70, resetsAt: reset, at: late)
        ], preferences: preferences, now: late)
        let raised = ledger.process([
            weekly(id: "openai", name: "Codex", used: 82, resetsAt: reset, at: late),
            weekly(id: "cursor", name: "Cursor", used: 85, resetsAt: reset, at: late)
        ], preferences: preferences, now: late)
        XCTAssertEqual(raised.count, 2)
        ledger.save(to: folder)

        var reloaded = AlertLedger.load(from: folder)
        XCTAssertEqual(reloaded, ledger)
        XCTAssertEqual(reloaded.credentialRevisions, ["openai": revOpenAI, "cursor": revCursor])
        reloaded.useCredentialRevisions(["openai": revOpenAI, "cursor": revCursor])
        XCTAssertEqual(Set(reloaded.due(preferences: preferences, now: morning).map(\.provider)), ["openai", "cursor"])

        let nextOpenAI = UUID()
        reloaded.useCredentialRevisions(["openai": nextOpenAI, "cursor": revCursor])
        XCTAssertEqual(reloaded.credentialRevisions, ["openai": nextOpenAI, "cursor": revCursor])
        XCTAssertEqual(reloaded.due(preferences: preferences, now: morning).map(\.provider), ["cursor"])
        XCTAssertNil(reloaded.lastSeen["openai"])
        XCTAssertNotNil(reloaded.lastSeen["cursor"])

        let encoded = try RelayEnvelope.encoder.encode(reloaded)
        var roundtripped = try RelayEnvelope.decoder.decode(AlertLedger.self, from: encoded)
        XCTAssertEqual(roundtripped, reloaded)
        roundtripped.useCredentialRevisions(["cursor": revCursor])
        XCTAssertEqual(roundtripped.credentialRevisions, ["cursor": revCursor])
        XCTAssertEqual(roundtripped.pending.map(\.alert.provider), ["cursor"])

        roundtripped.useCredentialRevisions([:])
        XCTAssertNil(roundtripped.credentialRevisions)
        XCTAssertTrue(roundtripped.pending.isEmpty)
        XCTAssertNil(roundtripped.lastSeen["cursor"])

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: RelayEnvelope.encoder.encode(ledger)) as? [String: Any])
        object["credentialRevisions"] = ["openai": "not-a-uuid"]
        var corrupt = try RelayEnvelope.decoder.decode(AlertLedger.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(corrupt.credentialRevisions)
        corrupt.useCredentialRevisions(["openai": revOpenAI])
        XCTAssertNil(corrupt.lastSeen["openai"])
        XCTAssertEqual(corrupt.pending.map(\.alert.provider), ["cursor"])
    }

    func testPreservesPrefixSimilarSiblingsAcrossAllAlertState() throws {
        let late = utc(2026, 9, 25, 23)
        let sessionReset = late.addingTimeInterval(4 * 3600)
        let weeklyReset = utc(2026, 9, 28, 12)
        var ledger = AlertLedger()

        ledger.process([
            session(id: "grok", name: "Grok", used: 40, resetsAt: sessionReset, runsOutIn: nil, at: late),
            session(id: "grokBot", name: "Grok Bot", used: 40, resetsAt: sessionReset, runsOutIn: nil, at: late),
            weekly(id: "openai", name: "Codex", used: 70, resetsAt: weeklyReset, at: late),
            weekly(id: "openaiOrg", name: "OpenAI API", used: 70, resetsAt: weeklyReset, at: late)
        ], preferences: preferences, now: late)

        let raised = ledger.process([
            session(id: "grok", name: "Grok", used: 60, resetsAt: sessionReset, runsOutIn: 90 * 60, at: late),
            session(id: "grokBot", name: "Grok Bot", used: 60, resetsAt: sessionReset, runsOutIn: 90 * 60, at: late),
            weekly(id: "openai", name: "Codex", used: 97, resetsAt: weeklyReset, at: late),
            weekly(id: "openaiOrg", name: "OpenAI API", used: 97, resetsAt: weeklyReset, at: late)
        ], preferences: preferences, now: late)
        XCTAssertEqual(raised.count, 4)

        let urgent = ledger.due(preferences: preferences, now: late)
        XCTAssertEqual(Set(urgent.map(\.provider)), ["openai", "openaiOrg"])
        let shown = ledger.settle(urgent, delivery: nil, showsHere: true, now: late)
        XCTAssertEqual(shown.count, 2)
        XCTAssertNotNil(ledger.levelsSent["openai/weekly/threshold"])
        XCTAssertNotNil(ledger.levelsSent["openaiOrg/weekly/threshold"])

        ledger.useCredentialRevisions(["grok": UUID(), "openai": UUID()])

        XCTAssertNil(ledger.lastSeen["grok"])
        XCTAssertNil(ledger.lastSeen["openai"])
        XCTAssertNotNil(ledger.lastSeen["grokBot"])
        XCTAssertNotNil(ledger.lastSeen["openaiOrg"])
        XCTAssertNil(ledger.levelsSent["openai/weekly/threshold"])
        XCTAssertNotNil(ledger.levelsSent["openaiOrg/weekly/threshold"])
        XCTAssertEqual(ledger.pending.map(\.alert.provider), ["grokBot"])
        for alert in urgent {
            XCTAssertNotNil(ledger.sent[alert.id])
            XCTAssertNotNil(ledger.shownHere[alert.id])
        }

        let driftedReset = sessionReset.addingTimeInterval(600)
        XCTAssertTrue(ledger.process([
            session(id: "grokBot", name: "Grok Bot", used: 62, resetsAt: driftedReset, runsOutIn: 85 * 60, at: late.addingTimeInterval(60))
        ], preferences: preferences, now: late.addingTimeInterval(60)).isEmpty)

        ledger.process([
            session(id: "grok", name: "Grok", used: 40, resetsAt: driftedReset, runsOutIn: nil, at: late.addingTimeInterval(60))
        ], preferences: preferences, now: late.addingTimeInterval(60))
        let rearmedGrok = ledger.process([
            session(id: "grok", name: "Grok", used: 62, resetsAt: driftedReset, runsOutIn: 85 * 60, at: late.addingTimeInterval(120))
        ], preferences: preferences, now: late.addingTimeInterval(120))
        XCTAssertEqual(rearmedGrok.map(\.kind), [.runsOut])
        XCTAssertEqual(rearmedGrok.map(\.provider), ["grok"])
    }

    func testRetainsSentAndShownReceiptsPreventingReplayAndSameWindowRecross() throws {
        let reset = now.addingTimeInterval(2 * 86_400)
        var ledger = AlertLedger()

        ledger.process([weekly(id: "openai", name: "Codex", used: 70, resetsAt: reset)], preferences: awakePreferences, now: now)
        let first = ledger.process([weekly(id: "openai", name: "Codex", used: 82, resetsAt: reset)], preferences: awakePreferences, now: now.addingTimeInterval(60))
        XCTAssertEqual(first.map(\.level), [80])
        let firstID = try XCTUnwrap(first.first?.id)
        let shownFirst = ledger.settle(ledger.due(preferences: awakePreferences, now: now.addingTimeInterval(60)), delivery: nil, showsHere: true, now: now.addingTimeInterval(60))
        XCTAssertEqual(shownFirst.map(\.id), [firstID])

        let unsavedShownID = "evt-openai-weekly-reset-shown-only"
        ledger.markShownHere([unsavedShownID], at: now.addingTimeInterval(60))

        ledger.useCredentialRevisions(["openai": UUID()])
        XCTAssertNil(ledger.lastSeen["openai"])
        XCTAssertTrue(ledger.levelsSent.isEmpty)
        XCTAssertNotNil(ledger.sent[firstID])
        XCTAssertNotNil(ledger.shownHere[firstID])
        XCTAssertNotNil(ledger.shownHere[unsavedShownID])

        XCTAssertTrue(ledger.process([weekly(id: "openai", name: "Codex", used: 82, resetsAt: reset, at: now.addingTimeInterval(120))], preferences: awakePreferences, now: now.addingTimeInterval(120)).isEmpty)
        XCTAssertTrue(ledger.process([weekly(id: "openai", name: "Codex", used: 82, resetsAt: reset, at: now.addingTimeInterval(180))], preferences: awakePreferences, now: now.addingTimeInterval(180)).isEmpty)
        XCTAssertTrue(ledger.process([weekly(id: "openai", name: "Codex", used: 70, resetsAt: reset, at: now.addingTimeInterval(240))], preferences: awakePreferences, now: now.addingTimeInterval(240)).isEmpty)
        XCTAssertTrue(ledger.process([weekly(id: "openai", name: "Codex", used: 84, resetsAt: reset, at: now.addingTimeInterval(300))], preferences: awakePreferences, now: now.addingTimeInterval(300)).isEmpty)
        XCTAssertTrue(ledger.due(preferences: awakePreferences, now: now.addingTimeInterval(300)).isEmpty)

        let repeatShownAlert = UsageAlert(id: unsavedShownID, provider: "openai", kind: .reset, level: 0, title: "Reset", body: "Reset", isUrgent: false)
        XCTAssertTrue(ledger.settle([repeatShownAlert], delivery: AlertLedger.Delivery(), showsHere: true, now: now.addingTimeInterval(300)).isEmpty)
    }

    func testEscalationToHigherLevelAndSubsequentResetAfterRotation() {
        let reset = now.addingTimeInterval(2 * 86_400)
        var ledger = AlertLedger()

        ledger.process([weekly(id: "openai", name: "Codex", used: 70, resetsAt: reset)], preferences: awakePreferences, now: now)
        let eighty = ledger.process([weekly(id: "openai", name: "Codex", used: 82, resetsAt: reset)], preferences: awakePreferences, now: now.addingTimeInterval(60))
        XCTAssertEqual(eighty.map(\.level), [80])
        ledger.markSent(eighty.map(\.id), at: now.addingTimeInterval(60))

        ledger.useCredentialRevisions(["openai": UUID()])

        XCTAssertTrue(ledger.process([weekly(id: "openai", name: "Codex", used: 75, resetsAt: reset, at: now.addingTimeInterval(120))], preferences: awakePreferences, now: now.addingTimeInterval(120)).isEmpty)
        let ninetyFive = ledger.process([weekly(id: "openai", name: "Codex", used: 96, resetsAt: reset, at: now.addingTimeInterval(180))], preferences: awakePreferences, now: now.addingTimeInterval(180))
        XCTAssertEqual(ninetyFive.map(\.level), [95])
        XCTAssertEqual(ledger.due(preferences: awakePreferences, now: now.addingTimeInterval(180)).map(\.level), [95])
        ledger.markSent(ninetyFive.map(\.id), at: now.addingTimeInterval(180))

        let nextWindowTime = reset.addingTimeInterval(3600)
        let nextReset = nextWindowTime.addingTimeInterval(7 * 86_400)
        ledger.useCredentialRevisions(["openai": UUID()])
        XCTAssertTrue(ledger.process([weekly(id: "openai", name: "Codex", used: 70, resetsAt: nextReset, at: nextWindowTime)], preferences: awakePreferences, now: nextWindowTime).isEmpty)
        let nextEighty = ledger.process([weekly(id: "openai", name: "Codex", used: 82, resetsAt: nextReset, at: nextWindowTime.addingTimeInterval(60))], preferences: awakePreferences, now: nextWindowTime.addingTimeInterval(60))
        XCTAssertEqual(nextEighty.map(\.level), [80])
        XCTAssertEqual(ledger.due(preferences: awakePreferences, now: nextWindowTime.addingTimeInterval(60)).map(\.level), [80])
    }

    func testHigherSentLevelSupersedesLowerLevelInSameWindowAndDailyBucketThenRearms() {
        let reset = now.addingTimeInterval(2 * 86_400)
        var ledger = AlertLedger()

        ledger.process([weekly(id: "openai", name: "Codex", used: 70, resetsAt: reset)], preferences: awakePreferences, now: now)
        let ninetyFive = ledger.process([weekly(id: "openai", name: "Codex", used: 97, resetsAt: reset)], preferences: awakePreferences, now: now.addingTimeInterval(60))
        XCTAssertEqual(ninetyFive.map(\.level), [95])
        ledger.markSent(ninetyFive.map(\.id), at: now.addingTimeInterval(60))

        ledger.useCredentialRevisions(["openai": UUID()])
        XCTAssertTrue(ledger.levelsSent.isEmpty)

        ledger.process([weekly(id: "openai", name: "Codex", used: 70, resetsAt: reset, at: now.addingTimeInterval(120))], preferences: awakePreferences, now: now.addingTimeInterval(120))
        ledger.process([weekly(id: "openai", name: "Codex", used: 82, resetsAt: reset, at: now.addingTimeInterval(180))], preferences: awakePreferences, now: now.addingTimeInterval(180))
        XCTAssertTrue(ledger.pending.isEmpty)
        XCTAssertTrue(ledger.due(preferences: awakePreferences, now: now.addingTimeInterval(180)).isEmpty)

        let afterReset = reset.addingTimeInterval(3600)
        let nextReset = afterReset.addingTimeInterval(7 * 86_400)
        ledger.process([weekly(id: "openai", name: "Codex", used: 70, resetsAt: nextReset, at: afterReset)], preferences: awakePreferences, now: afterReset)
        ledger.process([weekly(id: "openai", name: "Codex", used: 82, resetsAt: nextReset, at: afterReset.addingTimeInterval(60))], preferences: awakePreferences, now: afterReset.addingTimeInterval(60))
        let nextDue = ledger.due(preferences: awakePreferences, now: afterReset.addingTimeInterval(60))
        XCTAssertEqual(nextDue.map(\.kind), [.reset, .threshold])
        XCTAssertEqual(nextDue.last?.level, 80)

        let dayOne = utc(2026, 9, 25, 12)
        let dayOneLater = utc(2026, 9, 25, 14)
        let dayTwo = utc(2026, 9, 26, 12)
        var balanceLedger = AlertLedger()

        balanceLedger.process([balance(remaining: 10, at: dayOne)], preferences: awakePreferences, now: dayOne)
        let critical = balanceLedger.process([balance(remaining: 0.5, at: dayOne.addingTimeInterval(60))], preferences: awakePreferences, now: dayOne.addingTimeInterval(60))
        XCTAssertEqual(critical.map(\.kind), [.lowBalance])
        XCTAssertEqual(critical.map(\.level), [95])
        balanceLedger.markSent(critical.map(\.id), at: dayOne.addingTimeInterval(60))

        balanceLedger.useCredentialRevisions(["deepseek": UUID()])
        XCTAssertTrue(balanceLedger.levelsSent.isEmpty)

        balanceLedger.process([balance(remaining: 10, at: dayOneLater)], preferences: awakePreferences, now: dayOneLater)
        balanceLedger.process([balance(remaining: 3, at: dayOneLater.addingTimeInterval(60))], preferences: awakePreferences, now: dayOneLater.addingTimeInterval(60))
        XCTAssertTrue(balanceLedger.pending.isEmpty)
        XCTAssertTrue(balanceLedger.due(preferences: awakePreferences, now: dayOneLater.addingTimeInterval(60)).isEmpty)

        balanceLedger.process([balance(remaining: 10, at: dayTwo)], preferences: awakePreferences, now: dayTwo)
        balanceLedger.process([balance(remaining: 3, at: dayTwo.addingTimeInterval(60))], preferences: awakePreferences, now: dayTwo.addingTimeInterval(60))
        let nextDayDue = balanceLedger.due(preferences: awakePreferences, now: dayTwo.addingTimeInterval(60))
        XCTAssertEqual(nextDayDue.map(\.kind), [.lowBalance])
        XCTAssertEqual(nextDayDue.map(\.level), [80])
    }

    func testRotationClearsHeldRunOutInstanceAndRequiresFreshBaseline() {
        let late = utc(2026, 9, 25, 23)
        let reset = late.addingTimeInterval(4 * 3600)
        var ledger = AlertLedger()

        ledger.process([session(id: "openai", name: "Codex", used: 40, resetsAt: reset, runsOutIn: nil, at: late)], preferences: preferences, now: late)
        let held = ledger.process([session(id: "openai", name: "Codex", used: 60, resetsAt: reset, runsOutIn: 90 * 60, at: late)], preferences: preferences, now: late)
        XCTAssertEqual(held.map(\.kind), [.runsOut])
        XCTAssertTrue(ledger.due(preferences: preferences, now: late).isEmpty)

        ledger.useCredentialRevisions(["openai": UUID()])
        XCTAssertTrue(ledger.pending.isEmpty)
        XCTAssertNil(ledger.lastSeen["openai"])

        XCTAssertTrue(ledger.process([
            session(id: "openai", name: "Codex", used: 60, resetsAt: reset, state: "stale", runsOutIn: 20 * 60, at: late.addingTimeInterval(60))
        ], preferences: awakePreferences, now: late.addingTimeInterval(60)).isEmpty)

        let driftedReset = reset.addingTimeInterval(600)
        ledger.process([
            session(id: "openai", name: "Codex", used: 40, resetsAt: driftedReset, runsOutIn: nil, at: late.addingTimeInterval(120))
        ], preferences: awakePreferences, now: late.addingTimeInterval(120))
        let rearmed = ledger.process([
            session(id: "openai", name: "Codex", used: 60, resetsAt: driftedReset, runsOutIn: 90 * 60, at: late.addingTimeInterval(180))
        ], preferences: awakePreferences, now: late.addingTimeInterval(180))
        XCTAssertEqual(rearmed.map(\.kind), [.runsOut])
        ledger.markSent(rearmed.map(\.id), at: late.addingTimeInterval(180))

        ledger.useCredentialRevisions(["openai": UUID()])
        ledger.process([
            session(id: "openai", name: "Codex", used: 40, resetsAt: driftedReset, runsOutIn: nil, at: late.addingTimeInterval(240))
        ], preferences: awakePreferences, now: late.addingTimeInterval(240))
        XCTAssertTrue(ledger.process([
            session(id: "openai", name: "Codex", used: 60, resetsAt: driftedReset, runsOutIn: 85 * 60, at: late.addingTimeInterval(300))
        ], preferences: awakePreferences, now: late.addingTimeInterval(300)).isEmpty)

        let nextWindowTime = late.addingTimeInterval(4.5 * 3600)
        let nextReset = nextWindowTime.addingTimeInterval(4 * 3600)
        let nextWindow = ledger.process([
            session(id: "openai", name: "Codex", used: 60, resetsAt: nextReset, runsOutIn: 90 * 60, at: nextWindowTime)
        ], preferences: awakePreferences, now: nextWindowTime)
        XCTAssertEqual(nextWindow.map(\.kind), [.runsOut])
        XCTAssertNotEqual(nextWindow.first?.id, rearmed.first?.id)
    }
}
