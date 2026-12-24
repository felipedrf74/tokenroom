import XCTest
@testable import Tokenroom

final class NewsRankingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSource(
        id: String,
        name: String = "Lab Alpha",
        url: String = "https://lab-alpha.example/rss.xml",
        provider: Provider? = nil,
        kind: NewsSourceKind = .officialAnnouncement,
        requiresAITopic: Bool = false
    ) -> FeedSource {
        FeedSource(id: id, name: name, url: URL(string: url)!, provider: provider, requiresAITopic: requiresAITopic, kind: kind)
    }

    private func makeItem(
        id: String,
        title: String,
        source: FeedSource,
        hoursAgo: Double = 2,
        excerpt: String? = "Detailed release notes about the change.",
        categories: [String]? = nil
    ) -> FeedItem {
        let date = now.addingTimeInterval(-hoursAgo * 3600)
        return FeedItem(
            id: id,
            title: title,
            link: URL(string: "https://lab-alpha.example/posts/\(id)"),
            published: date,
            source: source.name,
            sourceID: source.id,
            kind: source.kind,
            publisherPublishedAt: date,
            excerpt: excerpt,
            excerptIsPlainText: true,
            categories: categories
        )
    }

    func testDeterminismAndTieBreakingAcrossShuffledInputs() {
        let source = makeSource(id: "lab-alpha", name: "Lab Alpha")
        let a = makeItem(id: "a", title: "Routine platform note", source: source, hoursAgo: 4)
        let b = makeItem(id: "b", title: "Routine platform note", source: source, hoursAgo: 4)
        let c = makeItem(id: "c", title: "Routine platform note", source: source, hoursAgo: 2)
        let context = NewsRankingContext(now: now)

        let forward = NewsRanking.rank([a, b, c], sources: [source], context: context)
        let reversed = NewsRanking.rank([c, b, a], sources: [source], context: context)
        let rotated = NewsRanking.rank([b, c, a], sources: [source], context: context)

        XCTAssertEqual(forward.map(\.id), reversed.map(\.id))
        XCTAssertEqual(forward.map(\.id), rotated.map(\.id))
        XCTAssertEqual(forward.map(\.item.id), ["c", "a", "b"])
    }

    func testConnectedProviderAndSiblingAffinityBoost() {
        let claudeFeed = makeSource(id: "lab-claude", name: "Tool Alpha", provider: .claude)
        let devinFeed = makeSource(id: "lab-devin", name: "Tool Beta", provider: .devin)

        let claudePost = makeItem(id: "c", title: "Platform release notes", source: claudeFeed, hoursAgo: 6)
        let devinPost = makeItem(id: "d", title: "Platform release notes", source: devinFeed, hoursAgo: 6)

        let context = NewsRankingContext(now: now, connectedProviders: [.anthropicOrg])
        let ranked = NewsRanking.rank([devinPost, claudePost], sources: [claudeFeed, devinFeed], context: context)

        let claudeScore = try! XCTUnwrap(ranked.first { $0.item.id == "c" })
        let devinScore = try! XCTUnwrap(ranked.first { $0.item.id == "d" })
        XCTAssertTrue(claudeScore.signals.isConnectedSource)
        XCTAssertFalse(devinScore.signals.isConnectedSource)
        XCTAssertGreaterThan(claudeScore.score, devinScore.score)
    }

    func testTopicSignalsExcerptWeightingAndPatchPenalties() {
        let blog = makeSource(id: "lab-alpha", name: "Lab Alpha")
        let cli = makeSource(id: "tool-forge", name: "Tool Forge", url: "https://github.com/org/tool-forge/releases.atom")

        let titleLaunch = makeItem(id: "p1", title: "Introducing Claude Opus 6.0", source: blog, hoursAgo: 4, excerpt: "Details inside.")
        let excerptLaunch = makeItem(id: "p2", title: "Platform update for teams", source: blog, hoursAgo: 4, excerpt: "Includes Claude Opus 6.0 system card and availability.")
        let routine = makeItem(id: "r1", title: "Platform update for teams", source: blog, hoursAgo: 4, excerpt: "General workspace note.")
        let barePatch = makeItem(id: "b1", title: "v1.4.2", source: cli, hoursAgo: 1, excerpt: "Fixed spacing in terminal.")
        let securityPatch = makeItem(id: "b2", title: "v1.4.3", source: cli, hoursAgo: 1, excerpt: "Fixes CVE-2026-9001 credential leak in sandbox.")
        let metadataOnly = makeItem(id: "b3", title: "v1.4.4", source: cli, hoursAgo: 1, excerpt: "PyPI: https://pypi.example/tool-forge/1.4.4/ pip install tool-forge==1.4.4")

        let ranked = NewsRanking.rank([routine, excerptLaunch, titleLaunch, barePatch, securityPatch, metadataOnly], sources: [blog, cli], context: NewsRankingContext(now: now))
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.item.id, $0) })

        XCTAssertGreaterThan(byID["p1"]!.score, byID["p2"]!.score)
        XCTAssertGreaterThan(byID["p2"]!.score, byID["r1"]!.score)
        XCTAssertTrue(byID["b1"]!.signals.isBarePatch)
        XCTAssertFalse(byID["b2"]!.signals.isBarePatch)
        XCTAssertTrue(byID["b2"]!.signals.isSecurity)
        XCTAssertGreaterThan(byID["b2"]!.score, byID["b1"]!.score)
        XCTAssertTrue(byID["b3"]!.signals.isMetadataOnly)
        XCTAssertLessThan(byID["b3"]!.score, byID["b1"]!.score)
    }

    func testStructuredCategoriesAndCustomerPRDemotion() {
        let blog = makeSource(id: "lab-alpha", name: "Lab Alpha")
        let product = makeItem(id: "prod", title: "Introducing Nova 4.2", source: blog, hoursAgo: 6, categories: ["Product"])
        let startup = makeItem(id: "corp", title: "Partner gets faster workflows with GPT-9.1", source: blog, hoursAgo: 1, excerpt: "Discover how Partner uses tools.", categories: ["Startup"])
        let nonprofit = makeItem(id: "np", title: "A new fund for science grants", source: blog, hoursAgo: 1, categories: ["Gemini models", "Nonprofits"])

        let ranked = NewsRanking.rank([startup, nonprofit, product], sources: [blog], context: NewsRankingContext(now: now))
        XCTAssertEqual(ranked.first?.item.id, "prod")
        XCTAssertTrue(ranked.first { $0.item.id == "corp" }!.signals.isDemotedCategoryOrPR)
        XCTAssertFalse(ranked.first { $0.item.id == "corp" }!.signals.isModelLaunch)
        XCTAssertTrue(ranked.first { $0.item.id == "np" }!.signals.isDemotedCategoryOrPR)
    }

    func testRecencyHalfLifeFutureAndUndatedGuards() {
        let voice = makeSource(id: "voice-one", name: "Voice One", kind: .commentary)
        let cli = makeSource(id: "tool-forge", name: "Tool Forge", url: "https://github.com/org/tool-forge/releases.atom")

        let essay = makeItem(id: "essay", title: "Deep analysis of reasoning evals", source: voice, hoursAgo: 48)
        let oldPatch = makeItem(id: "patch", title: "v1.2.3", source: cli, hoursAgo: 48, excerpt: "Minor bug fixes.")
        let future = FeedItem(id: "future", title: "Tomorrow launch", published: now.addingTimeInterval(3600), source: voice.name, sourceID: voice.id, kind: .commentary, publisherPublishedAt: now.addingTimeInterval(3600))
        let undated = FeedItem(id: "undated", title: "Undated essay", published: nil, source: voice.name, sourceID: voice.id, kind: .commentary, publisherPublishedAt: nil)

        let context = NewsRankingContext(now: now)
        let ranked = NewsRanking.rank([oldPatch, essay, future, undated], sources: [voice, cli], context: context)
        XCTAssertNil(ranked.first { $0.item.id == "future" })
        XCTAssertGreaterThan(ranked.first { $0.item.id == "essay" }!.score, ranked.first { $0.item.id == "patch" }!.score)

        let futureDirect = NewsRanking.score(item: future, source: voice, context: context)
        XCTAssertEqual(futureDirect.score, 0)
        XCTAssertEqual(NewsRanking.freshnessFactor(for: .distantPast, editorialClass: .voice, incidentState: .unknown, now: now), NewsRanking.undatedFreshness)
    }

    func testActiveVsResolvedStatusFromStructuredPrefixOnly() {
        let statusFeed = makeSource(id: "status-alpha", name: "Alpha Status", provider: .openai, kind: .officialStatus)

        let activeA = makeItem(id: "a1", title: "API errors", source: statusFeed, hoursAgo: 1, excerpt: "Status: Investigating elevated error rates.")
        let activeB = makeItem(id: "a2", title: "API errors", source: statusFeed, hoursAgo: 1, excerpt: "Dec <var data-var='date'>21</var>, <var data-var='time'>16:37</var> UTC Identified - Root cause located.")
        let resolvedA = makeItem(id: "r1", title: "Major outage", source: statusFeed, hoursAgo: 1, excerpt: "Status: Resolved All services restored.")
        let resolvedB = makeItem(id: "r2", title: "Major outage", source: statusFeed, hoursAgo: 1, excerpt: "Dec 21, 18:00 UTC Resolved - Back to normal. Dec 21, 16:00 UTC Investigating - Looking into it.")
        let maintenance = makeItem(id: "m1", title: "Planned window", source: statusFeed, hoursAgo: 1, excerpt: "Dec 21, 18:00 UTC Scheduled - Database upgrade.")
        let unknown = makeItem(id: "u1", title: "Major outage resolved everywhere", source: statusFeed, hoursAgo: 1, excerpt: "We are reviewing telemetry logs.")
        let empty = makeItem(id: "u2", title: "Active outage right now", source: statusFeed, hoursAgo: 1, excerpt: nil)

        XCTAssertEqual(NewsStatusParser.state(of: activeA), .active)
        XCTAssertEqual(NewsStatusParser.state(of: activeB), .active)
        XCTAssertEqual(NewsStatusParser.state(of: resolvedA), .resolved)
        XCTAssertEqual(NewsStatusParser.state(of: resolvedB), .resolved)
        XCTAssertEqual(NewsStatusParser.state(of: maintenance), .maintenance)
        XCTAssertEqual(NewsStatusParser.state(of: unknown), .unknown)
        XCTAssertEqual(NewsStatusParser.state(of: empty), .unknown)

        let context = NewsRankingContext(now: now, connectedProviders: [.openai])
        let activeScore = NewsRanking.score(item: activeA, source: statusFeed, context: context).score
        let resolvedScore = NewsRanking.score(item: resolvedA, source: statusFeed, context: context).score
        XCTAssertGreaterThan(activeScore, resolvedScore + 40)
    }

    func testReadDemotionWithoutHidingAndHeroHysteresis() {
        let blog = makeSource(id: "lab-alpha", name: "Lab Alpha", provider: .claude)
        let strong = makeItem(id: "strong", title: "Introducing Claude Opus 6.0", source: blog, hoursAgo: 1)
        let closeUnread = makeItem(id: "close", title: "Platform notes for teams", source: blog, hoursAgo: 24)
        let weakUnread = makeItem(id: "weak", title: "Quarterly notes", source: blog, hoursAgo: 96, excerpt: "Short note.")

        let unreadScore = NewsRanking.score(item: strong, source: blog, context: NewsRankingContext(now: now))
        let readContext = NewsRankingContext(now: now, readIDs: [strong.stableID])
        let readScore = NewsRanking.score(item: strong, source: blog, context: readContext)

        XCTAssertTrue(readScore.signals.isRead)
        XCTAssertEqual(readScore.score, unreadScore.score * NewsRanking.readMultiplier, accuracy: 0.001)

        let closeRanked = NewsRanking.rank([strong, closeUnread], sources: [blog], context: readContext)
        XCTAssertEqual(closeRanked.count, 2)
        XCTAssertEqual(closeRanked.first?.item.id, "strong")
        XCTAssertEqual(NewsRanking.selectHero(from: closeRanked)?.item.id, "close")

        let farRanked = NewsRanking.rank([strong, weakUnread], sources: [blog], context: readContext)
        XCTAssertEqual(NewsRanking.selectHero(from: farRanked)?.item.id, "strong")
    }

    func testAITopicGateOnGeneralFeeds() {
        let wire = makeSource(id: "discussion-wire", name: "Wire", kind: .commentary, requiresAITopic: true)
        let offTopic = makeItem(id: "sport", title: "Sports broadcaster explores sale options", source: wire, excerpt: "Media rights negotiation updates.")
        let onTopic = makeItem(id: "agent", title: "Agent framework cuts inference cost", source: wire, excerpt: "Benchmarks for open weights.")

        let ranked = NewsRanking.rank([offTopic, onTopic], sources: [wire], context: NewsRankingContext(now: now))
        XCTAssertEqual(ranked.map(\.item.id), ["agent"])
    }

    func testDiversitySelectionCapsSourceFamilyAndProviderGroup() {
        let blogA = makeSource(id: "lab-a", name: "Lab A", provider: .claude)
        let cliA = makeSource(id: "cli-a", name: "CLI A", url: "https://github.com/org/cli-a/releases.atom", provider: .claude)
        let sdkA = makeSource(id: "sdk-a", name: "SDK A", url: "https://github.com/org/sdk-a/releases.atom", provider: .anthropicOrg)
        let items = (1...5).map { makeItem(id: "a\($0)", title: "Launch \($0)", source: blogA, hoursAgo: Double($0)) }
            + [makeItem(id: "c1", title: "CLI feature", source: cliA, hoursAgo: 1),
               makeItem(id: "s1", title: "SDK feature", source: sdkA, hoursAgo: 1)]

        let ranked = NewsRanking.rank(items, sources: [blogA, cliA, sdkA], context: NewsRankingContext(now: now))
        let picked = NewsRanking.selectDiverse(ranked, limit: 5, maxPerSourceFamily: 1, maxPerAffinityGroup: 2)
        XCTAssertEqual(picked.filter { $0.sourceFamily == "lab-a" }.count, 1)
        XCTAssertEqual(picked.filter { $0.affinityGroup == .anthropic }.count, 2)
    }
}
