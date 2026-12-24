import XCTest
@testable import Tokenroom

final class BlockedLimitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    private func window(_ id: String, _ used: Double, resetsIn hours: Double = 48) -> RelayWindow {
        let kind = switch id {
        case "session", "gemini-5h", "3p-5h", "a-interval": "session"
        case "cycle": "billingCycle"
        case "cursor-models", "other-models", "code-review": "pool"
        case "monthly": "monthly"
        default: "weekly"
        }
        return RelayWindow(id: id, kind: kind, title: kind == "session" ? "Session" : kind == "weekly" ? "Weekly" : id, used: used,
                           resetsAt: now.addingTimeInterval(hours * 3600), periodSec: kind == "session" ? 5 * 3600 : 7 * 86_400)
    }

    private func plan(_ provider: Provider, _ windows: [RelayWindow], state: String = "live") -> RelayProvider {
        RelayProvider(id: provider.rawValue, name: "Plan", shortName: "Plan", monogram: "P", tint: "#D97757", state: state,
                      checkedAt: now, fetchedAt: now, primaryWindowID: windows.first?.id, windows: windows)
    }

    private func blocked(_ provider: RelayProvider) -> [String: String] {
        provider.windows.reduce(into: [:]) { $0[$1.id] = provider.blockingLimit(for: $1, now: now)?.id }
    }

    func testAReachedWeekBlocksTheSessionEvenWithoutAWeeklyPair() throws {
        let provider = plan(.claude, [window("weekly", 100), window("session", 12, resetsIn: 2)])
        XCTAssertNil(provider.weeklyPair(now: now))
        XCTAssertEqual(blocked(provider), ["session": "weekly"])
        let board = UsageBoard([(provider, [:], "Mac", .mac)], showsAllClose: true, now: now)
        let session = try XCTUnwrap(board.plans.first?.summary.others.first)
        XCTAssertEqual(session.blockNote, "Blocked by weekly limit")
        XCTAssertNil(board.plans.first?.summary.lead?.blockNote)
    }

    func testOnlyASharedLimitBlocksTheOthers() {
        XCTAssertEqual(blocked(plan(.claude, [window("weekly", 40), window("session", 100, resetsIn: 2), window("limit-0", 20)])),
                       ["weekly": "session", "limit-0": "session"])
        XCTAssertEqual(blocked(plan(.claude, [window("weekly", 40), window("session", 10), window("limit-0", 100)])), [:], "One model's own limit")
        XCTAssertEqual(blocked(plan(.claude, [window("session", 100, resetsIn: 2), window("weekly", 100), window("limit-0", 20)])), ["limit-0": "weekly"],
                       "The one that holds it longest")
        XCTAssertEqual(blocked(plan(.openai, [window("weekly", 100), window("session", 5), window("code-review", 5)])), ["session": "weekly"])
        XCTAssertEqual(blocked(plan(.cursor, [window("cycle", 100), window("cursor-models", 60), window("other-models", 30)])),
                       ["cursor-models": "cycle", "other-models": "cycle"])
        XCTAssertEqual(blocked(plan(.antigravity, [window("gemini-weekly", 100), window("gemini-5h", 5), window("3p-weekly", 5), window("3p-5h", 5)])),
                       ["gemini-5h": "gemini-weekly"])
        XCTAssertEqual(blocked(plan(.copilot, [window("monthly", 100), window("weekly", 5)])), [:])
    }

    func testAnOldOrResetLimitBlocksNothing() {
        XCTAssertEqual(blocked(plan(.claude, [window("weekly", 100), window("session", 12)], state: "stale")), [:])
        XCTAssertEqual(blocked(plan(.claude, [window("weekly", 100, resetsIn: -1), window("session", 12)])), [:])
    }

    func testItAgreesWithTheWeeklyPair() {
        let plans: [(Provider, [String])] = [
            (.claude, ["weekly", "session", "limit-0"]), (.openai, ["weekly", "session"]), (.cursor, ["cycle", "cursor-models", "other-models"]),
            (.antigravity, ["gemini-weekly", "gemini-5h", "3p-weekly", "3p-5h"]), (.minimax, ["a-weekly", "a-interval"]), (.kimiCode, ["monthly", "weekly", "session"]),
        ]
        for (provider, ids) in plans {
            for mask in 0..<(1 << ids.count) {
                let reading = plan(provider, ids.enumerated().map { window($1, mask & (1 << $0) == 0 ? 30 + Double($0) : 100) })
                guard let pair = reading.weeklyPair(now: now) else { continue }
                XCTAssertEqual(reading.blockingLimit(for: pair.other, now: now) != nil, pair.hasBlockedBalance, "\(provider) \(mask)")
            }
        }
    }
}
