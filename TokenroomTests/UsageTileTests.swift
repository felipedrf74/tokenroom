import XCTest
@testable import Tokenroom

final class UsageTileTests: XCTestCase {
    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!

    private func provider(id: String = "claude", state: String = "live", primary: String? = nil, _ windows: [RelayWindow]) -> RelayProvider {
        RelayProvider(
            id: id, name: id, shortName: id, monogram: "C", tint: "#D97757", state: state,
            checkedAt: now, fetchedAt: now, primaryWindowID: primary ?? windows.first?.id, windows: windows
        )
    }

    private func weekly(_ used: Double, resetsIn: TimeInterval = 3 * 86_400) -> RelayWindow {
        RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: now.addingTimeInterval(resetsIn), periodSec: 7 * 86_400)
    }

    private func session(_ used: Double, resetsIn: TimeInterval = 2 * 3600, period: Double? = 5 * 3600) -> RelayWindow {
        RelayWindow(id: "session", kind: "session", title: "Session", used: used, resetsAt: now.addingTimeInterval(resetsIn), periodSec: period)
    }

    func testTracksStayInModelOrderAndExcludeStaleOrUnmeteredWindows() throws {
        let model = RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly", used: 38, resetsAt: now.addingTimeInterval(60))
        var reading = provider([weekly(25), model])
        for (general, fable) in [(25.0, 38.0), (100, 38), (25, 100), (100, 100)] {
            reading.windows[0].used = general
            reading.windows[1].used = fable
            let tracks = try XCTUnwrap(reading.quotaTracks(now: now))
            XCTAssertEqual(tracks.title(for: tracks.outer), "Weekly")
            XCTAssertEqual(tracks.title(for: tracks.inner), "Fable")
            XCTAssertEqual(tracks.outer.used, general)
            XCTAssertEqual(tracks.inner.used, fable)
        }
        XCTAssertNil(reading.quotaTracks(now: now.addingTimeInterval(60)))
        reading.windows[1].observedAt = now.addingTimeInterval(-ReadingFreshness.staleAfter - 1)
        XCTAssertNil(reading.quotaTracks(now: now))
        reading.windows[1] = model
        reading.windows[1].metered = false
        XCTAssertNil(reading.quotaTracks(now: now))
        XCTAssertNil(provider(state: "stale", [weekly(25), model]).quotaTracks(now: now))
    }

    func testTracksPreferTheTwoModelGroupsAndKeepSessionOnTheTile() throws {
        let gemini = RelayWindow(id: "gemini-weekly", kind: "weekly", title: "Gemini weekly", used: 36, resetsAt: nil)
        let other = RelayWindow(id: "3p-weekly", kind: "weekly", title: "Other models weekly", used: 84, resetsAt: nil)
        var hourly = session(21)
        hourly.id = "gemini-5h"
        hourly.title = "Gemini session"
        var reading = provider(id: "antigravity", [gemini, hourly, other])
        let tracks = try XCTUnwrap(reading.quotaTracks(now: now))
        XCTAssertEqual(tracks.outer, gemini)
        XCTAssertEqual(tracks.inner, other)
        XCTAssertEqual(UsageTiles.tile(for: reading, now: now).bar, hourly)
        let board = UsageBoard([(reading, [:], "Mac", .mac)], showsAllClose: false, now: now)
        XCTAssertEqual(board.plans.first?.tracks, tracks)
        XCTAssertEqual(board.plans.first?.isClose, true)
        reading.windows[2].used = 100
        XCTAssertEqual(reading.quotaTracks(now: now)?.outer, gemini)
        XCTAssertEqual(reading.quotaTracks(now: now)?.inner.id, other.id)
        XCTAssertEqual(reading.weeklyPair(now: now)?.leftText, "64% left")
    }

    func testCursorForecastFollowsTheModelGroupWithoutRepeatingTheCycle() throws {
        let start = now.addingTimeInterval(-6 * 86400)
        let end = now.addingTimeInterval(24 * 86400)
        let payload: [String: Any] = [
            "billingCycleStart": start.timeIntervalSince1970 * 1000,
            "billingCycleEnd": end.timeIntervalSince1970 * 1000,
            "planUsage": ["autoPercentUsed": 55, "apiPercentUsed": 12],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let snapshot = try CursorParser.snapshot(from: data, fetchedAt: now)
        var reading = RelayProvider(provider: .cursor, status: .live(snapshot), checkedAt: now)
        for cached in [false, true] {
            if cached {
                for index in reading.windows.indices where reading.windows[index].windowKind == .pool {
                    reading.windows[index].periodSec = nil
                    reading.windows[index].startsAt = nil
                }
            }
            let board = UsageBoard([(reading, [:], "Mac", .mac)], showsAllClose: false, now: now)
            let plan = try XCTUnwrap(board.plans.first)
            XCTAssertTrue(plan.isClose)
            XCTAssertEqual(board.close.map { $0.window.id }, ["cursor-models"])
            XCTAssertEqual(try XCTUnwrap(plan.outerPace?.elapsedFraction), 0.2, accuracy: 0.00001)
            XCTAssertLessThan(try XCTUnwrap(plan.outerPace?.runsOutAt), end)
            XCTAssertNil(plan.innerPace?.runsOutAt)
        }
    }

    func testCursorCycleDoesNotDuplicateOrBlockItsOwnModelGroups() throws {
        func cursor(_ plan: [String: Int]) throws -> RelayProvider {
            let data = try JSONSerialization.data(withJSONObject: ["planUsage": plan])
            let snapshot = try CursorParser.snapshot(from: data, fetchedAt: now)
            return RelayProvider(provider: .cursor, status: .live(snapshot), checkedAt: now)
        }
        for field in ["autoPercentUsed", "apiPercentUsed"] {
            let single = try cursor([field: 42])
            XCTAssertNil(single.quotaTracks(now: now))
            XCTAssertNil(UsageTiles.tile(for: single, now: now).bar)
            XCTAssertEqual(single.leadWindow(now: now)?.id, field == "autoPercentUsed" ? "cursor-models" : "other-models")
        }
        for (own, other) in [(55, 12), (100, 32), (32, 100), (100, 100), (0, 0)] {
            let reading = try cursor(["autoPercentUsed": own, "apiPercentUsed": other])
            let tracks = try XCTUnwrap(reading.quotaTracks(now: now))
            XCTAssertEqual(tracks.outer.id, "cursor-models")
            XCTAssertEqual(tracks.inner.id, "other-models")
            XCTAssertNotEqual(reading.leadWindow(now: now)?.id, "cycle")
            let board = UsageBoard([(reading, [:], "Mac", .mac)], showsAllClose: true, now: now)
            XCTAssertEqual(board.plans.first?.tile.ring, tracks.outer)
            XCTAssertFalse(board.close.contains { $0.window.id == "cycle" })
            if (own == 100) != (other == 100) {
                let pair = try XCTUnwrap(reading.weeklyPair(now: now))
                XCTAssertFalse(pair.hasBlockedBalance)
                XCTAssertEqual(pair.leftText, "68% left")
                XCTAssertTrue(pair.additionalLimits.isEmpty)
            } else {
                XCTAssertNil(reading.weeklyPair(now: now))
            }
        }
        let fallback = try cursor(["autoPercentUsed": 0, "apiPercentUsed": 0, "totalPercentUsed": 75])
        XCTAssertNil(fallback.quotaTracks(now: now))
        XCTAssertEqual(fallback.leadWindow(now: now)?.used, 75)
    }

    func testReachedReviewTakesPriorityAndResetSessionStaysPending() throws {
        var review = RelayWindow(id: "code-review", kind: "weekly", title: "Code review", used: 100, resetsAt: nil)
        let short = session(10, resetsIn: 30)
        let limits = provider(id: "openai", [weekly(25), short, review])
        XCTAssertEqual(limits.quotaTracks(now: now)?.inner, review)
        review.used = 38
        let live = provider(id: "openai", [weekly(25), short, review])
        XCTAssertEqual(live.quotaTracks(now: now)?.inner, short)
        let reset = now.addingTimeInterval(31)
        XCTAssertEqual(live.quotaTracks(now: reset)?.inner, review)
        XCTAssertTrue(ReadingText.windowCountdown(short, now: reset).contains("awaiting reading"))
    }

    func testCodexTracksRequireASecondMeasuredLimit() throws {
        XCTAssertNil(provider(id: "openai", [weekly(66)]).quotaTracks(now: now))
        let reading = provider(id: "openai", [weekly(44), session(32)])
        let tracks = try XCTUnwrap(reading.quotaTracks(now: now))
        XCTAssertEqual(tracks.title(for: tracks.inner), "5h")
        XCTAssertEqual(WindowNames.title(kind: .session, title: "Spark", seconds: 18000), "Spark 5-hour")
        XCTAssertEqual(WindowNames.title(kind: .session, title: "5-hour", seconds: 18000), "5-hour")
    }

    func testSecondaryBarsRespectTheReportedGroupAndItsReset() throws {
        var model = RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly", used: 38, resetsAt: now.addingTimeInterval(30))
        let claude = provider([weekly(45), model])
        XCTAssertEqual(UsageTiles.tile(for: claude, now: now).bar?.id, model.id)
        XCTAssertNil(UsageTiles.tile(for: claude, now: now.addingTimeInterval(31)).bar)
        let blocked = try XCTUnwrap(provider([weekly(100), model]).weeklyPair(now: now))
        XCTAssertEqual(blocked.leftText, "62% left")
        XCTAssertTrue(blocked.hasBlockedBalance)
        model.used = 100
        let inverse = try XCTUnwrap(provider([weekly(45), model]).weeklyPair(now: now))
        XCTAssertEqual(inverse.leftText, "55% left")
        XCTAssertFalse(inverse.hasBlockedBalance)
        let cursor = provider(id: "cursor", [
            RelayWindow(id: "cycle", kind: "billingCycle", title: "This cycle", used: 80, resetsAt: nil),
            RelayWindow(id: "cursor-models", kind: "pool", title: "Cursor Models", used: 100, resetsAt: nil),
            RelayWindow(id: "other-models", kind: "pool", title: "Other Models", used: 32, resetsAt: nil),
        ])
        XCTAssertEqual(cursor.weeklyPair(now: now)?.leftText, "68% left")
        XCTAssertEqual(cursor.weeklyPair(now: now)?.hasBlockedBalance, false)
        XCTAssertNil(UsageTiles.tile(for: cursor, now: now).bar)
    }

    func testMiniMaxDailyCapBelongsToItsOwnWeeklyGroup() throws {
        let daily = RelayWindow(id: "video-interval", kind: "daily", title: "Video today", used: 100, resetsAt: nil)
        let group = RelayWindow(id: "video-weekly", kind: "weekly", title: "Video weekly", used: 32, resetsAt: nil)
        XCTAssertNil(provider(id: "minimax", [weekly(22), daily]).weeklyPair(now: now))
        let pair = try XCTUnwrap(provider(id: "minimax", [weekly(22), daily, group]).weeklyPair(now: now))
        XCTAssertEqual(pair.other.id, group.id)
        XCTAssertTrue(pair.hasBlockedBalance)
        XCTAssertEqual(pair.leftText, "68% left")
    }

    func testPeriodLimitsDoNotCreateIndependentModelBalances() throws {
        for id in ["openai", "zai", "kimiCode", "opencodeGo", "devin"] {
            let short = id == "devin" ? RelayWindow(id: "daily", kind: "daily", title: "Today", used: 100, resetsAt: nil) : session(100)
            let reading = provider(id: id, [weekly(45), short])
            let pair = try XCTUnwrap(reading.weeklyPair(now: now), id)
            XCTAssertEqual(pair.balanceTitle, "Weekly")
            XCTAssertEqual(pair.leftText, "55% left")
            XCTAssertTrue(pair.hasBlockedBalance)
            XCTAssertEqual(UsageTiles.tile(for: reading, now: now).ring?.id, "weekly")
        }
        let budget = RelayWindow(id: "spend", kind: "pool", title: "Spend limit", used: 100, resetsAt: nil)
        for id in ["openai", "grok", "grokBot", "copilot", "openrouter", "deepseek", "moonshot", "vercelGateway", "openaiOrg", "anthropicOrg", "xaiOrg"] {
            XCTAssertNil(provider(id: id, [weekly(50), budget]).weeklyPair(now: now))
        }
    }

    func testTheRingTakesTheLongWindowAndTheBarTheSession() {
        let both = UsageTiles.tile(for: provider(primary: "session", [session(40), weekly(64)]), now: now)
        XCTAssertEqual(both.ring?.id, "weekly")
        XCTAssertEqual(both.bar?.id, "session")
        XCTAssertNil(both.balance)

        let weeklyOnly = UsageTiles.tile(for: provider([weekly(23)]))
        XCTAssertEqual(weeklyOnly.ring?.id, "weekly")
        XCTAssertNil(weeklyOnly.bar)

        let sessionOnly = UsageTiles.tile(for: provider([session(30)]))
        XCTAssertEqual(sessionOnly.ring?.id, "session", "A provider with only a session shows it as the ring")
        XCTAssertNil(sessionOnly.bar)

        let cycle = RelayWindow(id: "cycle", kind: "billingCycle", title: "This cycle", used: 57, resetsAt: now.addingTimeInterval(14 * 86_400))
        XCTAssertEqual(UsageTiles.tile(for: provider(id: "cursor", [cycle])).ring?.id, "cycle")

        let balance = RelayWindow(id: "balance-usd", kind: "pool", title: "Balance", used: 0, resetsAt: nil, amount: QuotaAmount(remaining: 12.4, unit: "usd"), metered: false)
        let balanceTile = UsageTiles.tile(for: provider(id: "deepseek", [balance]))
        XCTAssertNil(balanceTile.ring)
        XCTAssertNil(balanceTile.bar)
        XCTAssertEqual(balanceTile.balance?.id, "balance-usd")
    }

    func testSessionsAreNamedByTheirLength() {
        XCTAssertEqual(session(10).displayTitle, "5-hour")
        XCTAssertEqual(session(10, period: nil).displayTitle, "5-hour", "Sessions are 5 hours unless the provider says otherwise")
        XCTAssertEqual(session(10, period: 4 * 3600).displayTitle, "4-hour")
        XCTAssertEqual(weekly(10).displayTitle, "Weekly")
        XCTAssertEqual(session(10).limitName, "5-hour limit")
        XCTAssertEqual(weekly(10).limitName, "weekly limit")
        XCTAssertEqual(RelayWindow(id: "premium", kind: "monthly", title: "Premium requests", used: 1, resetsAt: nil).limitName, "limit for premium requests")
        XCTAssertEqual(QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 10, resetsAt: nil, windowSeconds: 5 * 3600).displayTitle, "5-hour")
    }

    func testWindowNamesKeepWhatTellsLimitsApart() {
        let gemini = QuotaWindow(id: "gemini-5h", kind: .session, title: "Gemini session", usedPercent: 80, resetsAt: nil, windowSeconds: 5 * 3600)
        let others = QuotaWindow(id: "3p-5h", kind: .session, title: "Other models session", usedPercent: 80, resetsAt: nil, windowSeconds: 5 * 3600)
        XCTAssertEqual(gemini.displayTitle, "Gemini 5-hour", "Two 5-hour limits on one card stay apart")
        XCTAssertEqual(others.displayTitle, "Other models 5-hour")
        XCTAssertEqual(RelayWindow(gemini).limitName, "Gemini 5-hour limit")
        XCTAssertEqual(RelayWindow(others).limitName, "other models 5-hour limit")
        XCTAssertEqual(RelayWindow(id: "seven_day_opus", kind: "weekly", title: "Opus weekly", used: 90, resetsAt: nil).limitName, "Opus weekly limit", "A model's name keeps its capital")
        XCTAssertEqual(RelayWindow(id: "daily", kind: "daily", title: "Today", used: 80, resetsAt: nil).limitName, "daily limit", "Not \"today limit\"")
        XCTAssertEqual(RelayWindow(id: "premium_interactions", kind: "monthly", title: "AI credits", used: 80, resetsAt: nil).limitName, "limit for AI credits")
        XCTAssertEqual(RelayWindow(id: "cycle", kind: "billingCycle", title: "This cycle", used: 80, resetsAt: nil).limitName, "limit for this cycle")
        XCTAssertEqual(WindowNames.inSentence("Cursor Models"), "Cursor Models")
        XCTAssertEqual(WindowNames.inSentence("Weekly"), "weekly")
        XCTAssertEqual(WindowNames.inSentence("5-hour"), "5-hour")
    }

    func testCloseMeansEightyPercentUsedOrRunningOutBeforeTheReset() {
        XCTAssertTrue(UsageTiles.isClose(weekly(80), pace: nil))
        XCTAssertFalse(UsageTiles.isClose(weekly(79), pace: nil))

        let hot = session(60, resetsIn: 2.5 * 3600)
        let hotPace = UsageRanking.pace(for: hot, isStale: false, history: nil, now: now)
        XCTAssertEqual(hotPace?.verdict, .ahead)
        XCTAssertNotNil(hotPace?.runsOutAt)
        XCTAssertTrue(UsageTiles.isClose(hot, pace: hotPace))

        let lasting = Pace(verdict: .ahead, delta: 12, elapsedFraction: 0.5, resetsAt: now.addingTimeInterval(3600), runsOutAt: nil, severity: .none)
        XCTAssertFalse(UsageTiles.isClose(session(62), pace: lasting))

        let calm = session(20, resetsIn: 2.5 * 3600)
        XCTAssertFalse(UsageTiles.isClose(calm, pace: UsageRanking.pace(for: calm, isStale: false, history: nil, now: now)))

        let balance = RelayWindow(id: "balance-usd", kind: "pool", title: "Balance", used: 90, resetsAt: nil, metered: false)
        XCTAssertFalse(UsageTiles.isClose(balance, pace: nil), "An amount-only balance has no limit to be close to")
    }

    func testCloseWindowsPutTheMostUrgentFirst() {
        let readings: [(provider: RelayProvider, history: [String: UsageHistory])] = [
            (provider(id: "copilot", [RelayWindow(id: "premium", kind: "monthly", title: "Premium requests", used: 83, resetsAt: nil)]), [:]),
            (provider(id: "openai", [weekly(78, resetsIn: 74 * 3600), session(22, resetsIn: 3 * 3600 + 40 * 60)]), [:]),
            (provider(id: "claude", primary: "weekly", [session(86, resetsIn: 72 * 60), weekly(64, resetsIn: 53 * 3600)]), [:]),
            (provider(id: "kimiCode", [session(100, resetsIn: 90 * 60)]), [:]),
            (provider(id: "zai", state: "stale", [weekly(95)]), [:]),
            (provider(id: "grok", [weekly(23, resetsIn: 102 * 3600)]), [:]),
        ]
        let close = UsageTiles.closeWindows(readings, now: now)
        XCTAssertEqual(close.map { "\($0.provider.id)/\($0.window.id)" }, ["kimiCode/session", "claude/session", "openai/weekly", "zai/weekly", "copilot/premium"])
    }

    func testCloseWindowsAreNamedByProviderAndWindowNotPlace() {
        let claude = provider(id: "claude", [session(86, resetsIn: 72 * 60), weekly(92, resetsIn: 53 * 3600)])
        let openai = provider(id: "openai", [session(82, resetsIn: 60 * 60)])
        let before = UsageTiles.closeWindows([(claude, [:]), (openai, [:])], now: now)
        XCTAssertEqual(Set(before.map(\.id)).count, before.count, "Two windows of one provider are two rows")
        var busier = openai
        busier.windows[0].used = 100
        let after = UsageTiles.closeWindows([(claude, [:]), (busier, [:])], now: now)
        XCTAssertNotEqual(before.first?.id, after.first?.id, "Another window leads now")
        XCTAssertEqual(after.first?.id, "openai/session")
        XCTAssertEqual(Set(after.map(\.id)), Set(before.map(\.id)), "Each keeps its name wherever it's ranked")
    }

    func testTilesKeepTheirPlacesUntilRankedAgain() {
        let ranked = ["claude", "openai", "cursor"]
        XCTAssertEqual(UsageTiles.ordered(["openai", "claude", "cursor"], id: { $0 }, as: ranked), ranked, "A refresh that re-ranks doesn't move tiles")
        XCTAssertEqual(UsageTiles.ordered(["zai", "openai", "claude", "kimiCode"], id: { $0 }, as: ranked), ["claude", "openai", "zai", "kimiCode"],
                       "Providers new since the last look follow, in their rank; ones gone drop out")
        XCTAssertEqual(UsageTiles.ordered(["openai", "claude"], id: { $0 }, as: []), ["openai", "claude"], "Nothing ranked yet: rank order")
    }

    func testLeadSaysHowLongBeforeTheReset() {
        XCTAssertEqual(UsageTiles.lead(runsOut: now, resetsAt: now.addingTimeInterval(35 * 60)), "35 min before it resets")
        XCTAssertEqual(UsageTiles.lead(runsOut: now, resetsAt: now.addingTimeInterval(3600)), "1 hour before it resets")
        XCTAssertEqual(UsageTiles.lead(runsOut: now, resetsAt: now.addingTimeInterval(3 * 3600)), "3 hours before it resets")
        XCTAssertEqual(UsageTiles.lead(runsOut: now, resetsAt: now.addingTimeInterval(26 * 3600)), "1 day before it resets")
        XCTAssertEqual(UsageTiles.lead(runsOut: now, resetsAt: now.addingTimeInterval(47 * 3600)), "2 days before it resets")
    }
}
