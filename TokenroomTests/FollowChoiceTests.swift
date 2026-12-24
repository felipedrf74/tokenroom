import XCTest
@testable import Tokenroom

final class FollowChoiceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    private func window(_ id: String, _ kind: String, _ title: String, used: Double = 40, resetsIn hours: Double) -> RelayWindow {
        RelayWindow(id: id, kind: kind, title: title, used: used, resetsAt: now.addingTimeInterval(hours * 3600),
                    periodSec: kind == "session" ? 5 * 3600 : 7 * 86_400)
    }

    private func plan(_ windows: [RelayWindow], id: String = "claude", state: String = "live") -> RelayProvider {
        RelayProvider(id: id, name: id, shortName: id, monogram: "P", tint: "#D97757", state: state,
                      checkedAt: now, fetchedAt: now, primaryWindowID: windows.first?.id, windows: windows)
    }

    func testEveryLimitThatResetsSoonIsOfferedByNameWithTheHeroFirst() {
        let provider = plan([window("weekly", "weekly", "Weekly", resetsIn: 6), window("session", "session", "Session", resetsIn: 2),
                             window("limit-0", "weekly", "Fable weekly", resetsIn: 40)])
        let choices = provider.followChoices(lead: "session", following: [], now: now)
        XCTAssertEqual(choices.map(\.title), ["Follow 5-hour limit", "Follow weekly limit"])
        XCTAssertEqual(provider.followChoices(lead: "weekly", following: [], now: now).map(\.id), ["weekly", "session"])
        XCTAssertEqual(provider.followChoices(lead: "limit-0", following: [], now: now).map(\.id), ["weekly", "session"],
                       "The hero resets too late to follow")
    }

    func testReplacingTheFollowedLimitIsSpelledOutAndStoppingNamesIt() {
        let provider = plan([window("weekly", "weekly", "Weekly", used: 97, resetsIn: 6), window("session", "session", "Session", resetsIn: 2)])
        let choices = provider.followChoices(lead: "weekly", following: ["session"], now: now)
        XCTAssertEqual(choices.map(\.title), ["Follow weekly limit instead of 5-hour", "Stop following 5-hour limit"])
        XCTAssertEqual(choices.map(\.isFollowing), [false, true])
    }

    func testLimitsThatAreFollowedSideBySideReplaceNothing() {
        let provider = plan([window("primary", "weekly", "Weekly", resetsIn: 6), window("on-demand", "pool", "Extra", resetsIn: 6)], id: "grok")
        let choices = provider.followChoices(lead: "primary", following: ["on-demand"], now: now)
        XCTAssertEqual(choices.map(\.isFollowing), [false, true])
        XCTAssertEqual(choices.first?.replaces, [])
    }

    func testAFollowedLimitCanBeStoppedWhenItsReadingIsOldAndNothingNewStarts() {
        let provider = plan([window("weekly", "weekly", "Weekly", resetsIn: 6), window("session", "session", "Session", resetsIn: 2)], state: "stale")
        XCTAssertEqual(provider.followChoices(lead: "weekly", following: ["session"], now: now).map(\.title), ["Stop following 5-hour limit"])
        XCTAssertEqual(provider.followChoices(lead: "weekly", following: [], now: now), [])
    }
}
