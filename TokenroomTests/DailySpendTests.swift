import XCTest
@testable import Tokenroom

final class DailySpendTests: XCTestCase {
    override func tearDown() {
        TokenroomHTTP.overrideSession(nil)
        StubURLProtocol.reset()
        OrgSpend.resetCache()
        super.tearDown()
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        Calendar.gregorianUTC.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func usd(_ value: Double) -> String { AmountFormat.text(value, unit: "usd") }

    private func spend(_ totals: [Double], limit: Double? = nil) -> RelayWindow {
        RelayWindow(id: "spend-month", kind: "monthly", title: "This month", used: 0, resetsAt: utc(2027, 1, 1), startsAt: utc(2026, 12, 1),
                    amount: QuotaAmount(used: totals.reduce(0, +), limit: limit, unit: "usd"), metered: false,
                    days: DailySpend(start: utc(2026, 12, 1), totals: totals))
    }

    private func openAI(_ days: [(day: Int, total: Double)], dated: Bool = true) -> Data {
        let buckets: [[String: Any]] = days.map { entry in
            var bucket: [String: Any] = ["object": "bucket", "results": [["amount": ["value": entry.total, "currency": "usd"], "project_id": "proj_placeholder"]]]
            if dated { bucket["start_time"] = Int(utc(2026, 12, entry.day).timeIntervalSince1970) }
            return bucket
        }
        return try! JSONSerialization.data(withJSONObject: ["has_more": false, "next_page": NSNull(), "data": buckets])
    }

    private func anthropic(_ days: [(day: Int, cents: Double)]) -> Data {
        let buckets: [[String: Any]] = days.map { entry in
            ["starting_at": String(format: "2026-12-%02dT00:00:00Z", entry.day),
             "results": [["currency": "USD", "amount": String(entry.cents), "workspace_id": "wrkspc_placeholder", "cost_type": "tokens"]]]
        }
        return try! JSONSerialization.data(withJSONObject: ["has_more": false, "next_page": NSNull(), "data": buckets])
    }

    private func answer(_ handler: @escaping @Sendable (URLRequest) -> Data) {
        StubURLProtocol.reset()
        OrgSpend.resetCache()
        StubURLProtocol.handler = { request in (200, handler(request)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
    }

    func testDailyTotalsSurviveThePollsThatOnlyAskForTheLastTwoDays() async throws {
        func answers(from day: Int, _ body: Data) {
            let start = "start_time=\(Int(utc(2026, 12, day).timeIntervalSince1970))&"
            StubURLProtocol.handler = { ($0.url!.query! + "&").contains(start) ? (200, body) : (500, Data()) }
        }
        answer { _ in Data() }
        answers(from: 1, openAI([(1, 40), (2, 1.23456), (4, 3)]))

        let first = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: utc(2026, 12, 4, 9))
        XCTAssertEqual(first.windows[0].days, DailySpend(start: utc(2026, 12, 1), totals: [40, 1.235, 0, 3]), "A day without a bucket cost nothing")
        answers(from: 3, openAI([(3, 0), (4, 3.5), (5, 0)]))
        let second = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: utc(2026, 12, 4, 10))
        XCTAssertEqual(second.windows[0].days?.totals, [40, 1.235, 0, 3.5], "The tail replaces the days it covers; tomorrow's bucket isn't a day yet")
        XCTAssertEqual(StubURLProtocol.requests.count, 2, "One request a check, as before")
        answers(from: 3, openAI([(3, 0), (4, 3.5), (5, 2)]))
        let third = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: utc(2026, 12, 5, 7))
        XCTAssertEqual(third.windows[0].days?.totals, [40, 1.235, 0, 3.5, 2])
        answers(from: 4, openAI([(4, 3.5), (5, 2.5)]))
        let fourth = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: utc(2026, 12, 5, 8))
        XCTAssertEqual(fourth.windows[0].days?.totals, [40, 1.235, 0, 3.5, 2.5], "A day that closed is kept without asking for it again")
        XCTAssertEqual(StubURLProtocol.requests.count, 4)
    }

    func testQuietDaysAfterTheLastReportedOneCostNothing() async throws {
        let body = openAI((1...5).map { ($0, 100) })
        answer { _ in body }
        let now = utc(2026, 12, 15, 12)
        let window = RelayWindow(try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: now).windows[0])
        XCTAssertEqual(window.days?.totals, Array(repeating: 100, count: 5) + Array(repeating: 0, count: 8), "Closed days are zero; yesterday and today may still be late")
        let summary = try XCTUnwrap(DailySpendSummary(window: window, checkedAt: now, isLive: true, now: now))
        XCTAssertEqual(summary.facts.map(\.label), ["Today", "Yesterday", "Last 7 days"])
        XCTAssertEqual(summary.facts.map(\.value), ["None yet", "None yet", usd(0)])
        XCTAssertEqual(try XCTUnwrap(Forecast.dailyProjection(for: window, checkedAt: now, now: now)).total, 500, accuracy: 0.001)
        XCTAssertTrue(summary.note.hasPrefix("About \(usd(500)) for the month"), summary.note)
        XCTAssertEqual(Forecast.text(for: window, history: nil, checkedAt: now, now: now), "On track for \(usd(500)) this month")
        XCTAssertEqual(summary.today, 14, "The last known day isn't today")
        XCTAssertEqual(summary.bars.count, 13)
    }

    func testADayThatMayStillBeLateIsNotZero() async throws {
        let eight = (1...8).map { (day: $0, total: 10.0) }
        for (name, tail) in [("no buckets", []), ("empty buckets", [(day: 9, total: 0.0), (day: 10, total: 0.0)])] {
            let body = openAI(eight + tail)
            answer { _ in body }
            let now = utc(2026, 12, 10, 6)
            let window = RelayWindow(try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: now).windows[0])
            XCTAssertEqual(window.days?.totals, Array(repeating: 10, count: 8), name)
            let summary = try XCTUnwrap(DailySpendSummary(window: window, checkedAt: now, isLive: true, now: now))
            XCTAssertEqual(summary.facts.map(\.value), ["None yet", "None yet", usd(50)], name)
            XCTAssertEqual(try XCTUnwrap(Forecast.dailyProjection(for: window, checkedAt: now, now: now)).total, 80 + 10 + 10 + 21 * 10, accuracy: 0.001,
                           "\(name): a late day counts at the usual rate")

            let late = openAI([(9, 12), (10, 0)])
            StubURLProtocol.handler = { _ in (200, late) }
            let reported = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: utc(2026, 12, 10, 10))
            XCTAssertEqual(reported.windows[0].days?.totals, Array(repeating: 10, count: 8) + [12], "\(name): the late figure takes its place")
            let nothing = openAI([])
            StubURLProtocol.handler = { _ in (200, nothing) }
            let closed = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: utc(2026, 12, 11, 1))
            XCTAssertEqual(closed.windows[0].days?.totals, Array(repeating: 10, count: 8) + [0], "\(name): closed without a cost")
        }
    }

    func testSpendTooSmallToShowTodayDoesNotTurnALateYesterdayIntoZero() throws {
        let buckets = (1...8).map { OrgSpend.Bucket(start: utc(2026, 12, $0), total: 10) }
            + [OrgSpend.Bucket(start: utc(2026, 12, 9), total: 0), OrgSpend.Bucket(start: utc(2026, 12, 10), total: 0.0004)]
        let days = try XCTUnwrap(OrgSpend.daily(buckets, monthStart: utc(2026, 12, 1), now: utc(2026, 12, 10, 6)))
        XCTAssertEqual(days.totals, Array(repeating: 10, count: 8))
    }

    func testTheEstimateAgreesWithTheWeekWheneverSpendingStops() throws {
        for last in 1...22 {
            for read in (last + 1)...30 {
                let now = utc(2026, 12, read, 12)
                let buckets = (1...last).map { OrgSpend.Bucket(start: utc(2026, 12, $0), total: 100) }
                let days = try XCTUnwrap(OrgSpend.daily(buckets, monthStart: utc(2026, 12, 1), now: now))
                var window = spend(days.totals)
                window.days = days
                let summary = try XCTUnwrap(DailySpendSummary(window: window, checkedAt: now, isLive: true, now: now))
                guard summary.facts.last?.label == "Last 7 days", summary.facts.last?.value == usd(0) else { continue }
                let total = try XCTUnwrap(Forecast.dailyProjection(for: window, checkedAt: now, now: now)).total
                XCTAssertEqual(total, Double(last) * 100, accuracy: 0.001, "Nothing spent in a week, read on day \(read) after day \(last)")
            }
        }
    }

    func testAMonthUnderADollarShowsItsCents() throws {
        let now = utc(2026, 12, 4, 12)
        let window = spend([0.01, 0.01, 0.01, 0.01], limit: 0.25)
        let summary = try XCTUnwrap(DailySpendSummary(window: window, checkedAt: now, isLive: true, now: now))
        XCTAssertTrue(summary.note.hasPrefix("About \(usd(0.31)) for the month"), summary.note)
        XCTAssertEqual(Forecast.text(for: window, history: nil, checkedAt: now, now: now), "On track for \(usd(0.31)) this month, over budget")
        XCTAssertEqual(Forecast.projectionText(0.002, unit: "usd", budget: nil), "On track for <\(usd(0.01)) this month")
        XCTAssertEqual(Forecast.projectionText(1.4, unit: "usd", budget: nil), "On track for \(usd(1)) this month")
    }

    func testAnthropicCentsBecomeDailyDollars() async throws {
        let full = anthropic([(1, 1234.5), (2, 100)])
        answer { _ in full }
        let snapshot = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "placeholder", now: utc(2026, 12, 2, 9))
        XCTAssertEqual(snapshot.windows[0].days, DailySpend(start: utc(2026, 12, 1), totals: [12.345, 1]))
        XCTAssertEqual(snapshot.windows[0].amount?.used ?? 0, 13.345, accuracy: 0.0001)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testCostsWithoutDatesKeepTheTotalAndShowNoDays() async throws {
        let undated = openAI([(1, 40), (2, 2)], dated: false)
        answer { _ in undated }
        let snapshot = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "placeholder", now: utc(2026, 12, 2, 9))
        XCTAssertEqual(snapshot.windows[0].amount?.used, 42)
        XCTAssertNil(snapshot.windows[0].days)
    }

    func testOneExpensiveDayDoesntSetTheMonth() throws {
        let now = utc(2026, 12, 6, 12)
        let window = spend([500, 10, 10, 10, 10, 4])
        let projection = try XCTUnwrap(Forecast.dailyProjection(for: window, checkedAt: now, now: now))
        XCTAssertEqual(projection.total, 540 + 10 + 25 * 10, accuracy: 0.001, "What was spent, today at the usual rate, then 25 usual days")
        XCTAssertEqual(projection.fullDays, 5)
        XCTAssertEqual(Forecast.text(for: window, history: nil, checkedAt: now, now: now), "On track for \(usd(800)) this month")
        XCTAssertEqual(Forecast.text(for: spend([500, 10, 10, 10, 10, 4], limit: 600), history: nil, checkedAt: now, now: now),
                       "On track for \(usd(800)) this month, over budget")

        let settled = spend([500] + Array(repeating: 10, count: 9) + [30])
        let later = utc(2026, 12, 11, 12)
        let late = try XCTUnwrap(Forecast.dailyProjection(for: settled, checkedAt: later, now: later))
        XCTAssertEqual(late.fullDays, 7, "Only the last week sets the rate")
        XCTAssertEqual(late.total, 500 + 90 + 30 + 20 * 10, accuracy: 0.001, "A day already over the usual rate keeps what it cost")
    }

    func testAMonthIsEstimatedFromThreeFullDaysOnly() {
        let third = utc(2026, 12, 3, 23)
        XCTAssertNil(Forecast.text(for: spend([5, 5, 5]), history: nil, checkedAt: third, now: third), "Today isn't a full day")
        let fourth = utc(2026, 12, 4, 1)
        XCTAssertEqual(Forecast.text(for: spend([5, 5, 5]), history: nil, checkedAt: fourth, now: fourth), "On track for \(usd(155)) this month",
                       "A day not reported yet counts at the usual rate")
        XCTAssertNil(Forecast.text(for: spend([0, 0, 0, 0]), history: nil, checkedAt: fourth, now: fourth), "Nothing spent, nothing to project")
        XCTAssertNil(Forecast.text(for: spend([5, 5, 5, 5]), history: nil, checkedAt: fourth, now: utc(2026, 12, 5, 2)), "Over a day old")
        XCTAssertNil(Forecast.text(for: spend(Array(repeating: 5, count: 31)), history: nil, checkedAt: utc(2026, 12, 31, 20), now: utc(2027, 1, 1, 2)))
        var plain = spend([5, 5, 5])
        plain.days = nil
        let evening = utc(2026, 12, 4, 20)
        XCTAssertNotNil(Forecast.text(for: plain, history: nil, checkedAt: evening, now: evening), "Spend without days keeps the even estimate")
    }

    func testTheSummaryNamesTodayYesterdayAndTheWeek() throws {
        let now = utc(2026, 12, 9, 12)
        let window = spend([90, 1, 2, 3, 4, 5, 6, 7, 8])
        let summary = try XCTUnwrap(DailySpendSummary(window: window, checkedAt: now, isLive: true, now: now))
        XCTAssertEqual(summary.facts.map(\.label), ["Today", "Yesterday", "Last 7 days"])
        XCTAssertEqual(summary.facts.map(\.value), [usd(8), usd(7), usd(35)])
        XCTAssertEqual(summary.slots, 31)
        XCTAssertEqual(summary.bars.count, 9)
        XCTAssertEqual(summary.bars[0], 1)
        XCTAssertEqual(summary.bars[8], 8.0 / 90, accuracy: 0.0001)
        let month = try XCTUnwrap(Forecast.dailyProjection(for: window, checkedAt: now, now: now)).total
        XCTAssertEqual(summary.note, "About \(AmountFormat.text(month.rounded(), unit: "usd")) for the month, based on the last 7 full days without the highest and lowest. Days start at midnight UTC.")
        XCTAssertTrue(try XCTUnwrap(summary.highest).contains(usd(90)))
    }

    func testAnOldReadingNamesItsDaysInsteadOfToday() throws {
        let read = utc(2026, 12, 9, 22)
        let summary = try XCTUnwrap(DailySpendSummary(window: spend([90, 1, 2, 3, 4, 5, 6, 7, 8]), checkedAt: read, isLive: false, now: utc(2026, 12, 10, 3)))
        XCTAssertFalse(summary.facts.contains { ["Today", "Yesterday", "Last 7 days"].contains($0.label) }, "\(summary.facts)")
        XCTAssertEqual(summary.facts.map(\.value), [usd(8), usd(7), usd(35)])
        XCTAssertFalse(summary.note.contains("for the month"), "No estimate is shown for it")
    }

    func testTheFirstDaysOfAMonthShowOnlyWhatIsKnown() throws {
        let first = utc(2026, 12, 1, 12)
        let one = try XCTUnwrap(DailySpendSummary(window: spend([4]), checkedAt: first, isLive: true, now: first))
        XCTAssertEqual(one.facts.map(\.label), ["Today"], "Yesterday was another month, which isn't downloaded")
        XCTAssertEqual(one.note, "An estimate for the month needs 3 full days. Days start at midnight UTC.")

        let sixth = utc(2026, 12, 6, 12)
        let zero = try XCTUnwrap(DailySpendSummary(window: spend([0, 0, 0, 0, 0]), checkedAt: sixth, isLive: true, now: sixth))
        XCTAssertEqual(zero.facts.map(\.value), ["None yet", usd(0)])
        XCTAssertNil(zero.highest)
        XCTAssertEqual(zero.bars, [0, 0, 0, 0, 0])
        XCTAssertEqual(zero.note, "Days start at midnight UTC.")
        XCTAssertNil(DailySpendSummary(window: spend([]), checkedAt: sixth, isLive: true, now: sixth))
        XCTAssertNil(DailySpendSummary(window: spend([4]), checkedAt: first, isLive: false, now: utc(2027, 1, 2)), "That month is over")
    }

    func testDaysReachTheRelayAndOlderReadersStillReadIt() throws {
        let now = utc(2026, 12, 9, 12)
        let relay = spend([90, 1.235, 2])
        XCTAssertEqual(RelayWindow(QuotaWindow(relay)), relay)
        let provider = RelayProvider(id: "openaiOrg", name: "OpenAI API", shortName: "OpenAI API", monogram: "OA", tint: "#000000", state: "live", windows: [relay])
        let envelope = RelayEnvelope(producer: "mac", appVersion: "9", checkedAt: now, providers: [provider])
        XCTAssertEqual(try RelayEnvelope.decode(envelope.encoded()), envelope)
        XCTAssertEqual(envelope.minReader, 1)

        struct OlderEnvelope: Decodable {
            struct Provider: Decodable { var id: String; var windows: [Window] }
            struct Window: Decodable { var id: String; var used: Double; var amount: QuotaAmount?; var metered: Bool? }
            var minReader: Int
            var providers: [Provider]
        }
        let older = try RelayEnvelope.decoder.decode(OlderEnvelope.self, from: envelope.encoded())
        XCTAssertEqual(older.minReader, 1)
        XCTAssertEqual(older.providers[0].windows[0].amount?.used, relay.amount?.used)
    }

    func testDaysThatCantBeReadDontFailTheReading() throws {
        for broken in [#""soon""#, "7", "[1]", "{}", #"{"start":"x","totals":[1]}"#, #"{"start":1,"totals":["a"]}"#, "null"] {
            let json = #"{"id":"spend-month","kind":"monthly","title":"This month","used":3,"usedPercent":3,"amount":{"used":42,"unit":"usd"},"days":\#(broken)}"#
            let relay = try RelayEnvelope.decoder.decode(RelayWindow.self, from: Data(json.utf8))
            XCTAssertEqual(relay.amount?.used, 42, broken)
            XCTAssertNil(relay.days, broken)
            let quota = try JSONDecoder().decode(QuotaWindow.self, from: Data(json.utf8))
            XCTAssertEqual(quota.amount?.used, 42, broken)
            XCTAssertNil(quota.days, broken)
        }
    }
}
