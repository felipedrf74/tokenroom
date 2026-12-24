import XCTest
@testable import Tokenroom

final class PopoverGroupsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ id: String, _ used: Double, kind: WindowKind = .weekly, resetsIn: TimeInterval = 3 * 86_400) -> QuotaWindow {
        QuotaWindow(id: id, kind: kind, title: id.capitalized, usedPercent: used, resetsAt: now.addingTimeInterval(resetsIn), windowSeconds: 7 * 86_400)
    }

    private func snapshot(_ provider: Provider, _ windows: [QuotaWindow]) throws -> QuotaSnapshot {
        try QuotaSnapshot.headlined(by: windows, provider: provider, fetchedAt: now)
    }

    private func entry(_ provider: Provider, _ status: ProviderStatus, paces: [String: Pace] = [:], isShared: Bool = false) -> PopoverGroups.Entry {
        .init(provider: provider, reading: RelayProvider(provider: provider, status: status, checkedAt: now), paces: paces, isShared: isShared)
    }

    func testEveryProviderAppearsOnceWithUrgentPlansFirstAndTheMostRoomNext() throws {
        let groups = PopoverGroups.make([
            entry(.openai, .live(try snapshot(.openai, [window("weekly", 91)]))),
            entry(.claude, .live(try snapshot(.claude, [window("weekly", 64)]))),
            entry(.grok, .live(try snapshot(.grok, [window("weekly", 12)]))),
            entry(.cursor, .live(try snapshot(.cursor, [window("weekly", 40)]))),
        ], now: now)
        XCTAssertEqual(groups.attention, [.openai])
        XCTAssertEqual(groups.ready, [.grok, .cursor, .claude])
        XCTAssertTrue(groups.isSplit)
        XCTAssertEqual(Set(groups.shown).count, groups.shown.count)
    }

    func testOneGroupNeedsNoHeadings() throws {
        let calm = PopoverGroups.make([entry(.grok, .live(try snapshot(.grok, [window("weekly", 12)])))], now: now)
        XCTAssertFalse(calm.isSplit)
        XCTAssertEqual(calm.shown, [.grok])
        let urgent = PopoverGroups.make([entry(.grok, .live(try snapshot(.grok, [window("weekly", 95)])))], now: now)
        XCTAssertFalse(urgent.isSplit)
        XCTAssertEqual(urgent.shown, [.grok])
        XCTAssertFalse(PopoverGroups.make([], now: now).isSplit)
    }

    func testANearlyUsedSecondLimitNeedsAttentionAndRoomIsTheTightestLimit() throws {
        let groups = PopoverGroups.make([
            entry(.claude, .live(try snapshot(.claude, [window("weekly", 20), window("session", 92, kind: .session, resetsIn: 3600)]))),
            entry(.openai, .live(try snapshot(.openai, [window("weekly", 10), window("session", 70, kind: .session, resetsIn: 3600)]))),
            entry(.grok, .live(try snapshot(.grok, [window("weekly", 45)]))),
        ], now: now)
        XCTAssertEqual(groups.attention, [.claude])
        XCTAssertEqual(groups.ready, [.grok, .openai], "70% of a 5-hour limit leaves less room than 45% of a week")
    }

    func testRunningOutEarlyNeedsAttentionBeforeTheThreshold() throws {
        let reset = now.addingTimeInterval(3 * 86_400)
        let pace = Pace(verdict: .ahead, delta: 30, elapsedFraction: 0.3, resetsAt: reset, runsOutAt: now.addingTimeInterval(3600), severity: .tight)
        let status = ProviderStatus.live(try snapshot(.claude, [window("weekly", 60)]))
        XCTAssertTrue(PopoverGroups.needsAttention(entry(.claude, status, paces: ["weekly": pace]), now: now))
        XCTAssertFalse(PopoverGroups.needsAttention(entry(.claude, status), now: now))
    }

    func testASharedPlanOnlyCountsItsWeeklyLimit() throws {
        let status = ProviderStatus.live(try snapshot(.grok, [window("weekly", 20), window("session", 95, kind: .session, resetsIn: 3600)]))
        XCTAssertTrue(PopoverGroups.needsAttention(entry(.grok, status), now: now))
        XCTAssertFalse(PopoverGroups.needsAttention(entry(.grok, status, isShared: true), now: now))
    }

    func testReadingsThatCannotBeTrustedComeAfterLiveRoomAndAnExpiredSessionAsksForAction() throws {
        let balance = QuotaWindow(id: "balance", kind: .pool, title: "Balance", usedPercent: 0, resetsAt: nil,
                                  amount: QuotaAmount(remaining: 12, unit: "usd"), metered: false)
        let groups = PopoverGroups.make([
            entry(.zai, .loading),
            entry(.cursor, .stale(try snapshot(.cursor, [window("weekly", 5)]))),
            entry(.copilot, .live(try snapshot(.copilot, [window("weekly", 5, resetsIn: -60)]))),
            entry(.deepseek, .live(try snapshot(.deepseek, [balance]))),
            entry(.openai, .expired("Session expired", cached: try snapshot(.openai, [window("weekly", 5)]))),
            entry(.claude, .live(try snapshot(.claude, [window("weekly", 70)]))),
        ], now: now)
        XCTAssertEqual(groups.attention, [.openai])
        XCTAssertEqual(groups.ready, [.claude, .deepseek, .copilot, .cursor])
        XCTAssertEqual(groups.unread, [.zai], "A plan that was never read isn't ready to use")
        XCTAssertEqual(groups.shown.count, 6)
    }

    func testUrgentPlansAreOrderedByWhatRunsOutFirst() throws {
        func pace(_ provider: Provider, runsOutIn: TimeInterval, severity: Pace.Severity) -> [String: Pace] {
            ["weekly": Pace(verdict: .onPace, delta: 0, elapsedFraction: 0.3, resetsAt: now.addingTimeInterval(6 * 86_400),
                            runsOutAt: now.addingTimeInterval(runsOutIn), severity: severity)]
        }
        let groups = PopoverGroups.make([
            entry(.anthropicOrg, .live(try snapshot(.anthropicOrg, [window("weekly", 23)])), paces: pace(.anthropicOrg, runsOutIn: 4 * 86_400, severity: .tight)),
            entry(.copilot, .live(try snapshot(.copilot, [window("weekly", 82)]))),
            entry(.zai, .live(try snapshot(.zai, [window("weekly", 94)])), paces: pace(.zai, runsOutIn: 86_400, severity: .watch)),
            entry(.minimax, .live(try snapshot(.minimax, [window("weekly", 91)]))),
            entry(.openai, .expired("Session expired", cached: try snapshot(.openai, [window("weekly", 5)]))),
            entry(.claude, .live(try snapshot(.claude, [window("weekly", 20), window("session", 100, kind: .session, resetsIn: 3600)]))),
            entry(.grok, .live(try snapshot(.grok, [window("weekly", 10)]))),
        ], now: now)
        XCTAssertEqual(groups.attention, [.claude, .openai, .zai, .anthropicOrg, .minimax, .copilot])
        XCTAssertEqual(groups.ready, [.grok])
    }

    func testARunOutOnAnotherDayIsNotSaidToBeAtADay() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        for hours: Double in [1, 30, 192] {
            let moment = now.addingTimeInterval(hours * 3600)
            let text = PopoverInsights.mayRunOut(moment, now: now, timeZone: zone)
            let short = Pace.shortMoment(moment, now: now, timeZone: zone)
            XCTAssertEqual(text, hours == 1 ? "May run out at \(short)" : "May run out \(short)")
        }
    }

    func testTheResetMomentNamesTheTimeEvenWhenItIsAWeekAway() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let near = RelayWindow(window("weekly", 20, resetsIn: 2 * 86_400))
        XCTAssertEqual(PopoverInsights.resetMoment(near, now: now, timeZone: zone), Pace.shortMoment(near.resetsAt!, now: now, timeZone: zone))
        let far = RelayWindow(window("weekly", 20, resetsIn: 9 * 86_400))
        let text = try XCTUnwrap(PopoverInsights.exactReset(far, now: now, timeZone: zone))
        var time = Date.FormatStyle(date: .omitted, time: .shortened)
        time.timeZone = zone
        XCTAssertTrue(text.hasPrefix("Resets in 9d 0h · "), text)
        XCTAssertTrue(text.contains(far.resetsAt!.formatted(time)), text)
        let past = RelayWindow(window("weekly", 20, resetsIn: -60))
        XCTAssertNil(PopoverInsights.resetMoment(past, now: now, timeZone: zone))
        XCTAssertNil(PopoverInsights.remaining(past, now: now), "An elapsed window has no known remainder")
        XCTAssertEqual(PopoverInsights.remaining(near, now: now), "80% left")
    }

    @MainActor
    func testTheSecondLimitIsShownOnceAndNeverRepeatsTheFirst() throws {
        let both = try snapshot(.claude, [window("weekly", 20), window("session", 92, kind: .session, resetsIn: 3600)])
        let card = ProviderCard(provider: .claude, status: .live(both), checkedAt: now, date: now)
        let lead = try XCTUnwrap(card.limitingWindow)
        XCTAssertEqual(lead.id, "session")
        XCTAssertEqual(card.second(to: lead)?.id, "weekly")
        XCTAssertEqual(card.second(to: RelayWindow(both.windows[0]))?.id, "session")
        let single = ProviderCard(provider: .grok, status: .live(try snapshot(.grok, [window("weekly", 20)])), checkedAt: now, date: now)
        XCTAssertNil(single.second(to: try XCTUnwrap(single.reading.primaryWindow)))
        let spoken = PopoverProviderView(card: card, style: .orbit).summaryAccessibility(lead)
        XCTAssertTrue(spoken.contains("8% left"), spoken)
        XCTAssertTrue(spoken.contains("80% left"), spoken)
        XCTAssertTrue(spoken.contains("Weekly 20%"), spoken)
        XCTAssertEqual(spoken.components(separatedBy: "Weekly").count - 1, 1, "The second limit is spoken once: \(spoken)")
    }
}
