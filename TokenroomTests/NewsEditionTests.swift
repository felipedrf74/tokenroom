import XCTest
@testable import Tokenroom

final class NewsEditionTests: XCTestCase {
    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 26, hour: 12))!

    private func model(_ id: String, vendor: String = "anthropic", daysAgo: Double, expiresInDays: Double? = nil) -> ModelRelease {
        ModelRelease(
            id: "\(vendor)/\(id)", name: "Lab: \(id)", vendor: vendor, created: now.addingTimeInterval(-daysAgo * 86_400),
            contextLength: 1_000_000, promptPrice: 5, completionPrice: 25,
            expires: expiresInDays.map { now.addingTimeInterval($0 * 86_400) }
        )
    }

    private func today(models: [ModelRelease] = [], retiring: [ModelRelease] = []) -> NewsBriefing {
        NewsBriefing.build(models: models, retiring: retiring, announcements: [], sources: [], context: NewsRankingContext(now: now))
    }

    func testTheEditionLeadsWithTheNewestModelWhileItsRecent() {
        let new = model("new", daysAgo: 2), older = model("older", daysAgo: 5)
        let edition = today(models: [new, older, model("oldest", daysAgo: 20)])
        XCTAssertEqual(edition.lead, .model(new))
        XCTAssertEqual(edition.newModels, [older], "Only recent models appear on Today")

        let stale = today(models: [model("old", daysAgo: 20)])
        XCTAssertNil(stale.lead, "A model from weeks ago isn't a top story")
        XCTAssertTrue(stale.newModels.isEmpty)
    }

    func testAFeedIsNamedByWhatItCarries() throws {
        func kind(_ id: String) throws -> String { NewsEditions.kind(of: try XCTUnwrap(FeedSource.catalog.first { $0.id == id })) }
        XCTAssertEqual(try kind("claude-code"), "Changelog")
        XCTAssertEqual(try kind("codex-releases"), "Releases", "Codex is read from its GitHub releases")
        XCTAssertEqual(try kind("openai-news"), "News")
    }

    func testTodayListsOnlyWhatRetiresSoon() {
        let retiring = [model("soon", daysAgo: 100, expiresInDays: 6), model("later", daysAgo: 100, expiresInDays: 45), model("gone", daysAgo: 100, expiresInDays: -1)]
        let edition = today(retiring: retiring)
        XCTAssertEqual(edition.retiring.map(\.id), ["anthropic/soon"], "Only models retiring within 30 days, and not ones already gone")
        XCTAssertFalse(edition.isEmpty)
        XCTAssertTrue(today().isEmpty)
    }

    func testLabsShowTheirOrganizationsIcon() {
        XCTAssertEqual(NewsEditions.labProviders["anthropic"], .anthropicOrg)
        XCTAssertEqual(NewsEditions.labProviders["deepseek"], .deepseek)
        XCTAssertNil(NewsEditions.labProviders["google"], "Google has no organization icon; its models show a monogram")
        XCTAssertEqual(model("x", daysAgo: 1).contextText(locale: Locale(identifier: "en_US")), "1M", "In English; other languages abbreviate their own way")
    }

    func testTodayIsEmptyWhenOnlyDistantRetirementsAreCached() {
        let later = model("later", daysAgo: 100, expiresInDays: 45)
        XCTAssertTrue(today(retiring: [later]).isEmpty, "A retirement outside Today must not suppress its empty actions")
        XCTAssertTrue(today(models: [later], retiring: [later]).isEmpty, "Older cached models remain in the archive, not Today")
    }
}
