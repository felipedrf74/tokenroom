import XCTest
@testable import Tokenroom

final class WindowObservationTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ provider: Provider) throws -> QuotaSnapshot {
        try .headlined(by: [
            QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 70,
                        resetsAt: base.addingTimeInterval(600), startsAt: base.addingTimeInterval(-604_200)),
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 20,
                        resetsAt: base.addingTimeInterval(3_600)),
        ], provider: provider, fetchedAt: base)
    }

    private func codex(_ seconds: TimeInterval, _ windows: [CodexSessionReading.Window]) -> CodexSessionReading {
        CodexSessionReading(at: base.addingTimeInterval(seconds), plan: "pro", account: "", windows: windows)
    }

    private func bridge(_ seconds: TimeInterval, weekly: Double? = nil, session: Double? = nil, reset: Date? = nil) -> ClaudeBridgeReading {
        ClaudeBridgeReading(weeklyUsed: weekly, weeklyResetsAt: reset, sessionUsed: session, sessionResetsAt: nil,
                            at: base.addingTimeInterval(seconds))
    }

    func testLegacyWindowsUseTheSnapshotDateAndNewObservationsRoundTrip() throws {
        let legacy = Data(#"{"id":"weekly","kind":"weekly","title":"Weekly","usedPercent":70}"#.utf8)
        let window = try JSONDecoder().decode(QuotaWindow.self, from: legacy)
        XCTAssertNil(window.observedAt)
        XCTAssertNil(window.observationSource)
        let direct = try QuotaSnapshot.headlined(by: [window], provider: .openai, fetchedAt: base)
        let weekly = CodexSessionReading.Window(minutes: 10_080, used: 72, resetsAt: nil)
        XCTAssertNil(codex(0, [weekly]).merged(into: direct))
        let merged = try XCTUnwrap(codex(1, [weekly]).merged(into: direct))
        XCTAssertEqual(merged.fetchedAt, base.addingTimeInterval(1))
        XCTAssertEqual(merged.windows.first?.observedAt, merged.fetchedAt)
        XCTAssertEqual(merged.windows.first?.observationSource, "codexSession")
        let encoded = try JSONEncoder().encode(merged)
        XCTAssertEqual(try JSONDecoder().decode(QuotaSnapshot.self, from: encoded), merged)
    }

    func testSlowCodexResponsePreservesOnlyNewerLocalWindowsWithinTheSamePlan() throws {
        var direct = try snapshot(.openai)
        let event = codex(90, [.init(minutes: 10_080, used: 88, resetsAt: nil)])
        let partial = try XCTUnwrap(event.merged(into: direct))
        direct.fetchedAt = base.addingTimeInterval(30)
        direct.windows[1].usedPercent = 39
        let merged = CodexSessionReader.reconciling(direct, with: partial)
        XCTAssertEqual(merged.usedPercent, 88)
        XCTAssertEqual(merged.windows.map(\.usedPercent), [88, 39])
        XCTAssertEqual(merged.fetchedAt, direct.fetchedAt)
        direct.planLabel = "Different"
        XCTAssertEqual(CodexSessionReader.reconciling(direct, with: partial), direct)
        direct.planLabel = nil
        direct.fetchedAt = event.at.addingTimeInterval(1)
        XCTAssertEqual(CodexSessionReader.reconciling(direct, with: partial), direct)
    }

    @MainActor
    func testPartialCheckKeepsTheOriginalHourAndRecordsTheSessionInItsOwnHour() throws {
        let history = HistoryStore(directory: nil)
        var direct = try snapshot(.claude)
        let at = UsageHistory.hourStart(base).addingTimeInterval(3300)
        direct.fetchedAt = at
        history.record(direct, now: at)
        var partial = direct
        for offset in [600.0, 900] {
            let next = at.addingTimeInterval(offset)
            partial.windows[1].observedAt = next
            partial.windows[1].usedPercent = offset == 600 ? 40 : 50
            history.record(partial, now: next)
        }
        XCTAssertEqual(history.samples(provider: .claude, window: "session").map(\.date),
                       [at, at.addingTimeInterval(600), at.addingTimeInterval(900)])
        let weeks = history.weeks(for: .claude)
        XCTAssertEqual(weeks["session"]?.points.map(\.used), [20, 50])
        XCTAssertEqual(weeks["weekly"]?.points.map(\.used), [70])
    }

    func testReplayingAPartialUpdateDoesNotConfirmAnotherCheckOrRequestFallback() throws {
        var direct = try snapshot(.openai)
        direct.windows.append(QuotaWindow(id: "review", kind: .weekly, title: "Review", usedPercent: 0, resetsAt: nil))
        let event = codex(75, [.init(minutes: 10_080, used: 81, resetsAt: nil), .init(minutes: 300, used: 32, resetsAt: nil)])
        let merged = try XCTUnwrap(event.merged(into: direct))
        XCTAssertFalse(event.alreadyApplied(to: direct))
        XCTAssertTrue(event.alreadyApplied(to: merged))
        XCTAssertNil(event.merged(into: merged))
        XCTAssertEqual(QuotaStore.checkOutcome(merged, after: direct), "partial")
        XCTAssertNil(QuotaStore.checkOutcome(merged, after: merged))
        direct.planLabel = "Other"
        XCTAssertFalse(event.alreadyApplied(to: direct))
        let local = try XCTUnwrap(ClaudeClient.merged(snapshot(.claude), with: bridge(90, session: 59), now: base.addingTimeInterval(100)))
        XCTAssertNil(QuotaStore.checkOutcome(local, after: local))
    }

    func testCodexAppliesOnlyNewerWindowsFromAnOutOfOrderEvent() throws {
        var direct = try snapshot(.openai)
        direct.windows.append(QuotaWindow(id: "code-review", kind: .weekly, title: "Code review", usedPercent: 4, resetsAt: nil))
        let first = codex(90, [.init(minutes: 10_080, used: 88, resetsAt: nil)])
        let partial = try XCTUnwrap(first.merged(into: direct))
        XCTAssertEqual(partial.fetchedAt, base)
        XCTAssertEqual(partial.windows[0].observedAt, first.at)
        XCTAssertEqual(partial.windows[1], direct.windows[1])
        XCTAssertNil(first.merged(into: partial))
        let late = codex(60, [
            .init(minutes: 10_080, used: 75, resetsAt: base.addingTimeInterval(500)),
            .init(minutes: 300, used: 31, resetsAt: nil),
        ])
        let mixed = try XCTUnwrap(late.merged(into: partial))
        XCTAssertEqual(mixed.windows[0], partial.windows[0])
        XCTAssertEqual(mixed.usedPercent, 88)
        XCTAssertEqual(mixed.windows[1].observedAt, late.at)
        XCTAssertEqual(mixed.windows[1].observationSource, "codexSession")
        XCTAssertEqual(mixed.windows[1].usedPercent, 31)
        XCTAssertEqual(mixed.windows[2], direct.windows[2])
        XCTAssertEqual(mixed.fetchedAt, base)
        XCTAssertNil(late.merged(into: mixed))
    }

    func testNewResetCanLowerUsageWithoutInheritingThePreviousStart() throws {
        let reset = base.addingTimeInterval(605_400)
        let reading = codex(610, [.init(minutes: 10_080, used: 1, resetsAt: reset)])
        let codexResult = try XCTUnwrap(reading.merged(into: snapshot(.openai)))
        let newer = bridge(610, weekly: 1, reset: reset)
        let claudeResult = try XCTUnwrap(ClaudeClient.merged(snapshot(.claude), with: newer, now: newer.at))
        for result in [codexResult, claudeResult] {
            XCTAssertEqual(result.usedPercent, 1)
            XCTAssertEqual(result.resetsAt, reset)
            XCTAssertNil(result.windows.first?.startsAt)
            XCTAssertEqual(result.windows.first?.observedAt, newer.at)
            XCTAssertEqual(result.fetchedAt, base)
            XCTAssertNil(result.windows.last?.observedAt)
        }
    }

    func testBridgeRebuiltAfterRestartCannotPromoteAPartialObservation() throws {
        let event = bridge(300, session: 55)
        let cached = try XCTUnwrap(ClaudeClient.merged(snapshot(.claude), with: event, now: event.at))
        let restored = try XCTUnwrap(ClaudeClientState().bridgeAnswer(event, previous: cached, now: event.at))
        XCTAssertTrue(QuotaStore.replayedBridge(restored, after: cached))
        XCTAssertNil(QuotaStore.checkOutcome(restored, after: cached))
        let rebuilt = try XCTUnwrap(ClaudeClientState().bridgeAnswer(event, now: event.at))
        XCTAssertEqual(cached.windows.count, 2)
        XCTAssertEqual(rebuilt.windows.count, 1)
        XCTAssertTrue(QuotaStore.replayedBridge(rebuilt, after: cached))
        XCTAssertNil(QuotaStore.checkOutcome(rebuilt, after: cached))
        let newer = bridge(340, session: 56)
        let next = try XCTUnwrap(ClaudeClientState().bridgeAnswer(newer, now: newer.at))
        XCTAssertFalse(QuotaStore.replayedBridge(next, after: cached))
    }

    func testClaudeRejectsReplaysAndKeepsUnrelatedDirectAndBridgeLimits() throws {
        var direct = try snapshot(.claude)
        direct.windows.append(QuotaWindow(id: "seven_day_opus", kind: .weekly, title: "Opus weekly", usedPercent: 3, resetsAt: nil))
        let first = bridge(90, weekly: 84)
        let partial = try XCTUnwrap(ClaudeClient.merged(direct, with: first, now: first.at))
        XCTAssertEqual(partial.fetchedAt, base)
        XCTAssertEqual(partial.windows[0].observedAt, first.at)
        XCTAssertEqual(partial.windows[0].observationSource, "claudeBridge")
        XCTAssertEqual(partial.windows[1], direct.windows[1])
        XCTAssertNil(ClaudeClient.merged(partial, with: bridge(75, weekly: 73), now: first.at))
        XCTAssertNil(ClaudeClient.merged(partial, with: first, now: first.at))
        let late = bridge(60, weekly: 76, session: 31)
        let mixed = try XCTUnwrap(ClaudeClient.merged(partial, with: late, now: first.at))
        XCTAssertEqual(mixed.windows[0], partial.windows[0])
        XCTAssertEqual(mixed.windows[1].observedAt, late.at)
        XCTAssertEqual(mixed.windows[1].usedPercent, 31)
        XCTAssertEqual(mixed.windows[2], direct.windows[2])
        XCTAssertEqual(mixed.fetchedAt, base)
    }

    func testClaudeClientKeepsBridgeObservationsAcrossCallsAndForgetsThemOnSignIn() throws {
        let state = ClaudeClientState()
        let direct = try snapshot(.claude)
        state.recordDirect(direct)
        let weekly = bridge(120, weekly: 92)
        let session = bridge(100, session: 35)
        let shown = try XCTUnwrap(state.bridgeAnswer(weekly, now: weekly.at))
        let mixed = try XCTUnwrap(state.bridgeAnswer(session, previous: shown, now: weekly.at, allowReuse: false))
        XCTAssertEqual(mixed.windows.map(\.usedPercent), [92, 35])
        XCTAssertEqual(mixed.windows.map(\.observedAt), [weekly.at, session.at])
        XCTAssertEqual(mixed.fetchedAt, base)
        XCTAssertEqual(state.lastDirect, direct)
        XCTAssertNil(state.bridgeAnswer(bridge(80, weekly: 77), previous: mixed, now: weekly.at, allowReuse: false))
        XCTAssertEqual(state.bridgeAnswer(bridge(80, weekly: 77), now: weekly.at), mixed)
        state.forgetDirect()
        let alone = try XCTUnwrap(state.bridgeAnswer(bridge(150, session: 4), previous: mixed, now: base.addingTimeInterval(150)))
        XCTAssertEqual(alone.windows.map(\.id), ["session"])
        XCTAssertEqual(alone.windows.first?.observationSource, "claudeBridge")
        XCTAssertEqual(alone.windows.first?.observedAt, alone.fetchedAt)
    }

    func testRestoredBridgeObservationsKeepTheirLastCompleteDateUntilTheNextDirectRead() throws {
        let full = bridge(30, weekly: 79, session: 31)
        let complete = try XCTUnwrap(ClaudeClient.combined(nil, full, now: full.at))
        let weekly = bridge(70, weekly: 90)
        let partial = try XCTUnwrap(ClaudeClient.merged(complete, with: weekly, now: weekly.at))
        let state = ClaudeClientState()
        let replay = bridge(50, weekly: 82)
        XCTAssertNil(state.bridgeAnswer(replay, previous: partial, now: weekly.at, allowReuse: false))
        let session = bridge(80, session: 44)
        let updated = try XCTUnwrap(state.bridgeAnswer(session, now: session.at))
        XCTAssertEqual(updated.windows.map(\.usedPercent), [90, 44])
        XCTAssertEqual(updated.fetchedAt, full.at)
        var direct = try snapshot(.claude)
        direct.fetchedAt = base.addingTimeInterval(120)
        state.recordDirect(direct)
        XCTAssertNil(state.bridgeAnswer(session, now: direct.fetchedAt))
        let latest = bridge(130, session: 45)
        let next = try XCTUnwrap(state.bridgeAnswer(latest, now: latest.at))
        XCTAssertEqual(next.windows.first, direct.windows.first)
        XCTAssertEqual(next.fetchedAt, direct.fetchedAt)
    }
}
