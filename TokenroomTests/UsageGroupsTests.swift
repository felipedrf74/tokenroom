import XCTest
@testable import Tokenroom

final class UsageGroupsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)
    private let hour: TimeInterval = 3600

    private func window(_ id: String, _ used: Double, kind: String = "weekly", title: String = "Weekly", resetsIn: TimeInterval = 3 * 86_400,
                        runsOutIn: TimeInterval? = nil, metered: Bool? = nil, amount: QuotaAmount? = nil) -> RelayWindow {
        RelayWindow(id: id, kind: kind, title: title, used: used, resetsAt: now.addingTimeInterval(resetsIn),
                    periodSec: kind == "session" ? 5 * hour : 7 * 86_400, amount: amount, metered: metered,
                    pace: runsOutIn.map { RelayPace(runsOutAt: now.addingTimeInterval($0)) })
    }

    private func plan(_ id: String, _ windows: [RelayWindow], state: String = "live") -> RelayProvider {
        let checked = now.addingTimeInterval(state == "live" ? -60 : -3 * hour)
        return RelayProvider(id: id, name: id, shortName: id, monogram: "P", tint: "#D97757", state: state,
                             checkedAt: checked, fetchedAt: checked, primaryWindowID: windows.first?.id, windows: windows)
    }

    private func board(_ providers: [RelayProvider]) -> UsageBoard {
        UsageBoard(providers.map { ($0, [:], "Mac", .mac) }, showsAllClose: true, now: now)
    }

    func testEveryPlanIsShownOnceAndTheOnesWithRoomComeMostRoomFirst() {
        let groups = board([
            plan("half", [window("weekly", 50)]),
            plan("urgent", [window("weekly", 91), window("session", 97, kind: "session", title: "Session", resetsIn: hour)]),
            plan("free", [window("weekly", 5)]),
            plan("reached", [window("weekly", 100)]),
            plan("tightSession", [window("weekly", 5), window("session", 70, kind: "session", title: "Session", resetsIn: hour)]),
        ]).groups
        XCTAssertEqual(Set(groups.attention), ["urgent", "reached"])
        XCTAssertEqual(groups.attention.first, "reached", "A plan at its limit leads")
        XCTAssertEqual(groups.ready, ["free", "half", "tightSession"], "A plan has the room of its tightest limit")
    }

    func testAnExpiredSignInNeedsAttentionAndAnOldReadingComesLast() {
        let groups = board([
            plan("old", [window("weekly", 5)], state: "stale"),
            plan("expired", [window("weekly", 5)], state: "expired"),
            plan("balance", [window("balance", 0, kind: "pool", title: "Balance", metered: false, amount: QuotaAmount(remaining: 9, unit: "usd"))]),
            plan("waiting", [window("weekly", 5, resetsIn: -60)]),
            plan("live", [window("weekly", 60)]),
        ]).groups
        XCTAssertEqual(groups.attention, ["expired"])
        XCTAssertEqual(groups.ready, ["live", "balance", "waiting", "old"])
    }

    func testTheOrderHoldsUntilItIsRankedAgain() {
        let held = UsageGroups(attention: ["a", "b"], ready: ["c", "d", "e"])
        let latest = UsageGroups(attention: ["d", "b", "e", "new"], ready: ["a", "fresh", "c"], reached: ["d"])
        let shown = held.holding(latest)
        XCTAssertEqual(shown.attention, ["d", "a", "b", "new"], "Only a plan that reached its limit moves at once, to the top")
        XCTAssertEqual(shown.ready, ["c", "e", "fresh"])
        XCTAssertEqual(held.holding(UsageGroups(attention: ["b"], ready: ["c"])), UsageGroups(attention: ["b"], ready: ["c"]))
    }

    func testADifferentSetOfPlansRanksAtOnce() {
        let latest = UsageGroups(attention: ["x"], ready: ["y"])
        XCTAssertEqual(UsageGroups().holding(latest), latest)
        XCTAssertEqual(UsageGroups(attention: ["a"], ready: ["b"]).holding(latest), latest)
    }

    func testHoldingNeverDropsOrRepeatsAPlan() {
        let ids = ["a", "b", "c", "d", "e", "f"]
        for seed in 0..<729 {
            var split = seed
            var held = UsageGroups(), latest = UsageGroups()
            for id in ids {
                switch split % 3 {
                case 0: held.attention.append(id); latest.ready.append(id)
                case 1: held.ready.append(id); latest.attention.append(id)
                default: latest.ready.append(id)
                }
                split /= 3
            }
            latest.reached = Set(latest.attention).intersection(["b", "e"])
            let shown = held.holding(latest)
            XCTAssertEqual((shown.attention + shown.ready).sorted(), ids)
            XCTAssertEqual(shown.holding(latest), shown, "Looking again changes nothing")
        }
    }

    func testAPlanThatReachesItsLimitDuringTheVisitIsNeverBehindShowMore() {
        let urgent = ["a", "b", "c", "d"].enumerated().map { plan($1, [window("weekly", 95 - Double($0))]) }
        let start = board(urgent + [plan("calm", [window("weekly", 40)])]).groups
        var held = HeldUsageGroups<Int>().showing(start, for: 0)
        XCTAssertEqual(held.groups.attention, ["a", "b", "c", "d"])

        var plans = urgent + [plan("calm", [window("weekly", 100)])]
        held = held.showing(board(plans).groups, for: 0)
        XCTAssertEqual(held.groups.attention, ["calm", "a", "b", "c", "d"])

        plans[3] = plan("d", [window("weekly", 100)])
        held = held.showing(board(plans).groups, for: 0)
        XCTAssertEqual(held.groups.attention, ["d", "calm", "a", "b", "c"], "It was already urgent, below the first three")

        plans.append(plan("late", [window("weekly", 100)]))
        held = held.showing(board(plans).groups, for: 0)
        XCTAssertEqual(held.groups.attention.first, "late", "A plan that arrives with its limit reached")
        XCTAssertEqual(held.showing(board(plans).groups, for: 0), held)
    }

    func testTheOrderHoldsFromTheFirstReadingsOn() {
        var held = HeldUsageGroups<Int>().showing(UsageGroups(), for: 0)
        held = held.showing(board([plan("a", [window("weekly", 20)]), plan("b", [window("weekly", 50)])]).groups, for: 0)
        XCTAssertEqual(held.groups.ready, ["a", "b"])
        held = held.showing(board([plan("a", [window("weekly", 60)]), plan("b", [window("weekly", 50)]), plan("c", [window("weekly", 1)])]).groups, for: 0)
        XCTAssertEqual(held.groups.ready, ["a", "b", "c"], "New numbers and new plans leave the first two where they were")
    }

    func testChangingAccountPlansOrSampleDataRanksAtOnce() {
        let sample = board([plan("claude", [window("weekly", 97)]), plan("openai", [window("weekly", 10)])]).groups
        let own = board([plan("claude", [window("weekly", 3)]), plan("openai", [window("weekly", 99)])]).groups
        let held = HeldUsageGroups<String>().showing(sample, for: "sample")
        XCTAssertEqual(held.showing(own, for: "own").groups, own)
        XCTAssertEqual(held.showing(own, for: "sample").groups.attention, ["claude"])
        XCTAssertEqual(held.showing(UsageGroups(), for: "sample").showing(own, for: "sample").groups, own, "The old account's readings went first")
    }

    func testUrgentPlansFoldOnlyAboveAReadyOneAndTheButtonCountsTheUsedUpOnes() {
        let urgent = ["a", "b", "c", "d", "e"]
        let tight = UsageGroups(attention: urgent)
        XCTAssertEqual(tight.folded, [])
        XCTAssertEqual(tight.leading, urgent)
        let split = UsageGroups(attention: urgent, ready: ["f"])
        XCTAssertEqual(split.leading, ["a", "b", "c"])
        XCTAssertEqual(split.folded, ["d", "e"])
        XCTAssertEqual(split.foldTitle(reached: ["a"]), "Show 2 more")
        XCTAssertEqual(split.foldTitle(reached: ["a", "e"]), "Show 2 more, 1 used up")
    }

    @MainActor
    func testRankingAgainHoldsEvenWhenTheOrderDidNotChange() async {
        let order = UsageOrder<UsageGroups, Int>()
        let start = UsageGroups(attention: ["a"], ready: ["b", "c"])
        let later = UsageGroups(attention: ["a"], ready: ["c", "b"])
        order.beginVisit()
        XCTAssertEqual(order.showing(start, for: 0), start)
        order.rank()
        XCTAssertEqual(order.showing(start, for: 0), start)
        XCTAssertEqual(order.showing(later, for: 0), start)
        order.showsAll = true
        await order.rank {}
        XCTAssertEqual(order.showing(later, for: 0), later)
        XCTAssertTrue(order.showsAll, "Refreshing stays in the same visit")

        await order.rank {
            order.beginVisit()
            XCTAssertEqual(order.showing(start, for: 0), start)
        }
        XCTAssertEqual(order.showing(later, for: 0), start, "A refresh from the visit before doesn't move this one")
        XCTAssertFalse(order.showsAll)
    }

    func testAnOldHighReadingComesAfterLiveOnesAndIsNeverReached() throws {
        let shown = board([
            plan("oldFull", [window("weekly", 100)], state: "stale"),
            plan("oldLow", [window("weekly", 5)], state: "stale"),
            plan("signIn", [window("weekly", 95)], state: "expired"),
            plan("close", [window("weekly", 85)]),
            plan("full", [window("weekly", 100)]),
            plan("calm", [window("weekly", 40)]),
        ])
        XCTAssertEqual(shown.groups.attention, ["full", "signIn", "close", "oldFull"])
        XCTAssertEqual(shown.groups.ready, ["calm", "oldLow"])
        XCTAssertEqual(shown.groups.reached, ["full"])
        let old = try XCTUnwrap(shown.plans.first?.summary)
        XCTAssertEqual(old.lead?.isCurrent, false)
        XCTAssertFalse(old.isReached, "Five hours ago isn't now")
    }

    func testALimitReadLongAgoInALivePlanIsNotCurrent() throws {
        var old = window("weekly", 100)
        old.observedAt = now.addingTimeInterval(-5 * hour)
        let shown = board([plan("old", [old]), plan("live", [window("weekly", 40)])])
        let summary = try XCTUnwrap(shown.plans.first?.summary)
        XCTAssertEqual(summary.lead?.isCurrent, false)
        XCTAssertFalse(summary.isReached)
        XCTAssertEqual(shown.groups, UsageGroups(ready: ["live", "old"]))
    }

    func testAPlanLeadsWithItsMostUrgentLimitThenItsTightest() throws {
        let urgent = try XCTUnwrap(board([plan("claude", [
            window("weekly", 60), window("session", 70, kind: "session", title: "Session", resetsIn: 4 * hour, runsOutIn: hour),
        ])]).plans.first?.summary)
        XCTAssertEqual(urgent.lead?.id, "session")
        XCTAssertEqual(urgent.lead?.isClose, true)
        XCTAssertEqual(urgent.others.map(\.id), ["weekly"])

        let calm = try XCTUnwrap(board([plan("openai", [
            window("weekly", 10), window("session", 40, kind: "session", title: "Session", resetsIn: 4 * hour),
        ])]).plans.first?.summary)
        XCTAssertEqual(calm.lead?.id, "session")
        XCTAssertFalse(calm.isReached)

        let reached = try XCTUnwrap(board([plan("cursor", [window("weekly", 100)])]).plans.first?.summary)
        XCTAssertTrue(reached.isReached)
        let reset = try XCTUnwrap(board([plan("cursor", [window("weekly", 100, resetsIn: -60)])]).plans.first?.summary)
        XCTAssertFalse(reset.isReached, "A limit past its reset isn't reached")
        XCTAssertEqual(reset.lead?.isAwaiting, true)
    }

    func testABalanceHasNoLimit() throws {
        let balance = window("balance", 0, kind: "pool", title: "Balance", metered: false, amount: QuotaAmount(remaining: 9, unit: "usd"))
        let summary = try XCTUnwrap(board([plan("deepseek", [balance])]).plans.first?.summary)
        XCTAssertNil(summary.lead)
        XCTAssertEqual(summary.balance, balance)
    }

    func testTheRingsShowTheLimitTheHeadlineNames() throws {
        for used in [(40.0, 10.0, 20.0), (40, 10, 90), (10, 85, 20), (100, 40, 20)] {
            let summary = try XCTUnwrap(board([plan("claude", [
                window("weekly", used.0), window("session", used.1, kind: "session", title: "Session", resetsIn: hour),
                window("limit-0", used.2, title: "Opus weekly"),
            ])]).plans.first?.summary)
            let lead = try XCTUnwrap(summary.lead)
            if let tracks = summary.tracks { XCTAssertTrue(tracks.contains(lead.window)) }
            XCTAssertEqual(summary.others.count, 2)
        }
    }
}
