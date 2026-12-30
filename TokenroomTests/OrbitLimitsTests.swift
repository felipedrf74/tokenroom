import XCTest
@testable import Tokenroom

final class OrbitLimitsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func limits(_ provider: Provider, _ windows: [RelayWindow]) -> [PlanLimit] {
        let reading = RelayProvider(id: provider.rawValue, name: "Plan", shortName: "Plan", monogram: "P",
                                    tint: "#D97757", state: "live", checkedAt: now, fetchedAt: now, windows: windows)
        let plan = UsageBoard([(reading, [:], "", .mac)], showsAllClose: true, now: now).plans[0]
        return OrbitLimits(provider: reading, plan: plan, now: now).limits
    }

    private func window(_ id: String, _ kind: String, _ used: Double) -> RelayWindow {
        RelayWindow(id: id, kind: kind, title: id, used: used, resetsAt: now.addingTimeInterval(3600))
    }

    func testClaudeKeepsWeekAndFableOnRingsWhenSessionRunsOut() {
        let windows = [window("session", "session", 100), window("limit-opus", "weekly", 90),
                       window("limit-fable", "weekly", 27), window("weekly", "weekly", 64)]
        let result = limits(.claude, windows)
        XCTAssertEqual(result.map(\.id), ["weekly", "limit-fable", "session", "limit-opus"])
        XCTAssertTrue(result[2].isReached)
        XCTAssertEqual(OrbitLimits.value(result[1], remaining: true), "73%")
        XCTAssertEqual(OrbitLimits.value(result[1], remaining: false), "27%")
    }

    func testAntigravityKeepsBothFamiliesWhenSessionResets() {
        var session = window("gemini-5h", "session", 100)
        session.resetsAt = now.addingTimeInterval(-1)
        let result = limits(.antigravity, [window("3p-5h", "session", 22), session, window("3p-weekly", "weekly", 10),
                                           window("gemini-weekly", "weekly", 32)])
        XCTAssertEqual(result.map(\.id), ["gemini-weekly", "gemini-5h", "3p-weekly", "3p-5h"])
        XCTAssertEqual(OrbitLimits.value(result[1], remaining: false), "—")
        XCTAssertEqual(OrbitLimits.value(result[1], remaining: true), "—")
        XCTAssertNil(OrbitLimits.runOut(result[1], now: now))
    }

    func testIndividuallyStaleFableStaysVisibleWithoutForecast() {
        var fable = window("limit-fable", "weekly", 95)
        fable.observedAt = now.addingTimeInterval(-86_400)
        let result = limits(.claude, [fable, window("weekly", "weekly", 30)])
        XCTAssertEqual(result.map(\.id), ["weekly", "limit-fable"])
        XCTAssertFalse(result[1].isCurrent)
        XCTAssertNil(OrbitLimits.runOut(result[1], now: now))
    }

    func testCodexKeepsWeeklyOutsideEvenWhenSessionLeads() {
        let result = limits(.openai, [window("session", "session", 96), window("weekly", "weekly", 0)])
        XCTAssertEqual(result.map(\.id), ["weekly", "session"])
        XCTAssertEqual(OrbitLimits.value(result[0], remaining: true), "100%")
    }
}
