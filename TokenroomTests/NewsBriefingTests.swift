import XCTest
@testable import Tokenroom

final class NewsBriefingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSource(
        id: String,
        name: String,
        url: String = "https://lab-alpha.example/rss.xml",
        provider: Provider? = nil,
        kind: NewsSourceKind = .officialAnnouncement
    ) -> FeedSource {
        FeedSource(id: id, name: name, url: URL(string: url)!, provider: provider, kind: kind)
    }

    private func makeItem(
        id: String,
        title: String,
        source: FeedSource,
        hoursAgo: Double = 2,
        excerpt: String? = "Detailed release notes with major new capability."
    ) -> FeedItem {
        let date = now.addingTimeInterval(-hoursAgo * 3600)
        return FeedItem(
            id: id,
            title: title,
            link: URL(string: "https://\(source.id).example/\(id)"),
            published: date,
            source: source.name,
            sourceID: source.id,
            kind: source.kind,
            publisherPublishedAt: date,
            excerpt: excerpt,
            excerptIsPlainText: true
        )
    }

    private func makeModel(
        id: String,
        name: String,
        vendor: String,
        daysAgo: Double = 2,
        expiresInDays: Double? = nil,
        price: Double = 2.0
    ) -> ModelRelease {
        ModelRelease(
            id: id,
            name: name,
            vendor: vendor,
            created: now.addingTimeInterval(-daysAgo * 86_400),
            contextLength: 200_000,
            promptPrice: price,
            completionPrice: price * 3,
            expires: expiresInDays.map { now.addingTimeInterval($0 * 86_400) }
        )
    }

    func testSectionCapsCrossSectionUniquenessAndPlatformLimits() {
        let blogs = (1...6).map { makeSource(id: "lab-\($0)", name: "Lab \($0)", url: "https://lab-\($0).example/rss.xml") }
        let tools = (1...8).map { makeSource(id: "tool-\($0)", name: "Tool \($0)", url: "https://github.com/org/tool-\($0)/releases.atom") }
        let voices = (1...6).map { makeSource(id: "voice-\($0)", name: "Voice \($0)", kind: .commentary) }
        let press = (1...6).map { makeSource(id: "discussion-\($0)", name: "Press \($0)", kind: .commentary) }
        let activeStatusSources = (1...3).map { makeSource(id: "status-a-\($0)", name: "Status A\($0)", kind: .officialStatus) }
        let resolvedStatusSources = (1...3).map { makeSource(id: "status-r-\($0)", name: "Status R\($0)", kind: .officialStatus) }

        var items: [FeedItem] = []
        for (i, src) in blogs.enumerated() {
            items.append(makeItem(id: "b\(i)", title: "Introducing Nova \(i + 1).0 with pricing drop", source: src, hoursAgo: Double(i + 1)))
        }
        for (i, src) in tools.enumerated() {
            items.append(makeItem(id: "t\(i)", title: "1.\(i).0", source: src, hoursAgo: Double(i + 2), excerpt: "New Features Added workflow automation and agent tools."))
        }
        let voiceTitles = [
            "Memory hierarchy patterns for long sessions",
            "Static analysis inside agentic loops",
            "Latency budgets for local inference engines",
            "Comparing structured output grammars",
            "Sandbox design for terminal tools",
            "Prompt caching lessons from production"
        ]
        let pressTitles = [
            "Open weights adoption across cloud regions",
            "Enterprise governance shifts toward verifiable evals",
            "Hardware roadmap for next generation accelerators",
            "Developer survey tracks editor workflow changes",
            "Standards group drafts tool protocol updates",
            "Regional capacity expands for inference clusters"
        ]
        for (i, src) in voices.enumerated() {
            items.append(makeItem(id: "v\(i)", title: voiceTitles[i], source: src, hoursAgo: Double(i + 3)))
        }
        for (i, src) in press.enumerated() {
            items.append(makeItem(id: "d\(i)", title: pressTitles[i], source: src, hoursAgo: Double(i + 3)))
        }
        for (i, src) in activeStatusSources.enumerated() {
            items.append(makeItem(id: "sa\(i)", title: "Elevated API errors", source: src, hoursAgo: Double(i + 1), excerpt: "Status: Investigating API failures."))
        }
        for (i, src) in resolvedStatusSources.enumerated() {
            items.append(makeItem(id: "sr\(i)", title: "Brief latency spike", source: src, hoursAgo: Double(i + 6), excerpt: "Status: Resolved latency returned to normal."))
        }

        let vendors = ["anthropic", "openai", "google", "deepseek", "x-ai", "z-ai"]
        let models = vendors.enumerated().map { idx, vendor in
            makeModel(id: "\(vendor)/model-\(idx)", name: "Model \(idx)", vendor: vendor, daysAgo: Double(idx + 1))
        }
        let retiring = vendors.prefix(5).enumerated().map { idx, vendor in
            makeModel(id: "\(vendor)/old-\(idx)", name: "Legacy \(idx)", vendor: vendor, daysAgo: 90, expiresInDays: Double(idx + 3))
        }
        let sources = blogs + tools + voices + press + activeStatusSources + resolvedStatusSources
        let context = NewsRankingContext(now: now, followedVendors: Set(vendors))

        let mac = NewsBriefing.build(models: models, retiring: retiring, announcements: items, sources: sources, context: context, limits: .mac)
        XCTAssertEqual(mac.activeStatus.count, 2)
        XCTAssertEqual(mac.activeStatusOverflow, 1)
        XCTAssertNotNil(mac.lead)
        XCTAssertEqual(mac.topStories.count, 3)
        XCTAssertEqual(mac.newModels.count, 4)
        XCTAssertEqual(mac.toolReleases.count, 6)
        XCTAssertEqual(mac.voices.count, 4)
        XCTAssertEqual(mac.industry.count, 4)
        XCTAssertEqual(mac.retiring.count, 3)
        XCTAssertEqual(mac.recentStatus.count, 2)

        let macStoryIDs = mac.orderedEntries.compactMap { entry -> String? in
            if case .story(let story) = entry { return story.id }
            return nil
        }
        XCTAssertEqual(Set(macStoryIDs).count, macStoryIDs.count)

        let mobile = NewsBriefing.build(models: models, retiring: retiring, announcements: items, sources: sources, context: context, limits: .mobile)
        XCTAssertEqual(mobile.activeStatus.count, 2)
        XCTAssertEqual(mobile.topStories.count, 4)
        XCTAssertEqual(mobile.newModels.count, 4)
        XCTAssertEqual(mobile.toolReleases.count, 5)
        XCTAssertEqual(mobile.voices.count, 3)
        XCTAssertEqual(mobile.industry.count, 3)
        XCTAssertEqual(mobile.retiring.count, 3)
        XCTAssertEqual(mobile.recentStatus.count, 2)
    }

    func testHideWhenEmptyAndModelHeroFallback() {
        let status = makeSource(id: "status-alpha", name: "Status Alpha", kind: .officialStatus)
        let oldResolved = makeItem(id: "old", title: "Old outage", source: status, hoursAgo: 96, excerpt: "Status: Resolved.")
        let empty = NewsBriefing.build(models: [], retiring: [], announcements: [oldResolved], sources: [status], context: NewsRankingContext(now: now))
        XCTAssertTrue(empty.activeStatus.isEmpty)
        XCTAssertTrue(empty.recentStatus.isEmpty)
        XCTAssertTrue(empty.isEmpty)

        let oldModel = makeModel(id: "openai/old", name: "Old Model", vendor: "openai", daysAgo: 20)
        let recentModel = makeModel(id: "openai/new", name: "Fresh Model", vendor: "openai", daysAgo: 3)
        let modelLead = NewsBriefing.build(models: [oldModel, recentModel], retiring: [], announcements: [], sources: [], context: NewsRankingContext(now: now, followedVendors: ["openai"]))
        XCTAssertEqual(modelLead.lead, .model(recentModel))
        XCTAssertTrue(modelLead.newModels.isEmpty)

        let onlyOld = NewsBriefing.build(models: [oldModel], retiring: [], announcements: [], sources: [], context: NewsRankingContext(now: now, followedVendors: ["openai"]))
        XCTAssertNil(onlyOld.lead)
        XCTAssertTrue(onlyOld.isEmpty)
    }

    func testModelDeduplicationAgainstCoveredLaunchAndSameDaySiblings() {
        let lab = makeSource(id: "lab-a", name: "Lab A", provider: .claude)
        let launch = makeItem(id: "l1", title: "Introducing Claude Opus 6.0 and Claude Sonnet 6.0", source: lab, hoursAgo: 2)
        let opus = makeModel(id: "anthropic/claude-opus-6-0", name: "Anthropic: Claude Opus 6.0", vendor: "anthropic", daysAgo: 1)
        let sonnet = makeModel(id: "anthropic/claude-sonnet-6-0", name: "Anthropic: Claude Sonnet 6.0", vendor: "anthropic", daysAgo: 1)
        let deepseekA = makeModel(id: "deepseek/v5-pro", name: "DeepSeek: DeepSeek V5 Pro", vendor: "deepseek", daysAgo: 2)
        let deepseekB = makeModel(id: "deepseek/v5-mini", name: "DeepSeek: DeepSeek V5 Mini", vendor: "deepseek", daysAgo: 2)
        let niche = makeModel(id: "niche-co/tiny-1", name: "NicheCo: Tiny 1", vendor: "niche-co", daysAgo: 1)

        let context = NewsRankingContext(now: now, connectedProviders: [.claude], followedVendors: ["anthropic", "deepseek", "niche-co"],
                                         knownModels: [opus, sonnet, deepseekA, deepseekB, niche])
        let briefing = NewsBriefing.build(
            models: [opus, sonnet, deepseekA, deepseekB, niche],
            retiring: [],
            announcements: [launch],
            sources: [lab],
            context: context
        )
        XCTAssertEqual(Set(briefing.newModels.map(\.id)), [deepseekA.id, deepseekB.id], "Neither the covered launch nor the niche model")
    }

    func testARowSaysItsReasonOnlyWhenItDiffersFromTheOneBefore() throws {
        let connected = (1...5).map { makeSource(id: "tool-\($0)", name: "Tool \($0)", url: "https://github.com/org/tool-\($0)/releases.atom", provider: $0 < 4 ? .claude : nil) }
        let context = NewsRankingContext(now: now, connectedProviders: [.claude])
        func story(_ source: FeedSource) -> NewsBriefingStory {
            let ranked = NewsRanking.score(item: makeItem(id: "item-\(source.id)", title: "New release", source: source), source: source, context: context)
            return NewsBriefingStory(ranked: ranked, cluster: NewsStoryCluster(lead: ranked.item, members: ranked.members, shape: .single, distinctSourceFamilies: 1, displayTitle: ranked.displayTitle),
                                     reason: NewsBriefing.reason(for: ranked, now: now))
        }
        let stories = connected.map(story)
        XCTAssertEqual(stories.map(\.reason), ["Connected tool", "Connected tool", "Connected tool", "Followed official source", "Followed official source"])
        XCTAssertEqual(NewsBriefing.markingRepeats(stories).map(\.rowReason), ["Connected tool", "", "", "Followed official source", ""])
        XCTAssertEqual(NewsBriefing.markingRepeats(stories, after: "Connected tool").map(\.rowReason), ["", "", "", "Followed official source", ""])
        XCTAssertEqual(NewsBriefing.markingRepeats(stories).map(\.reason), stories.map(\.reason), "The story's own page still says why it is there")

        let items = Dictionary(uniqueKeysWithValues: connected.map { ($0.id, [makeItem(id: "item-\($0.id)", title: "\($0.name) adds shared sessions", source: $0)]) })
        let briefing = NewsBriefing.build(models: [], retiring: [], announcements: items.values.flatMap { $0 }, sources: connected, context: context)
        guard case .story(let lead) = briefing.lead else { return XCTFail("No lead story") }
        XCTAssertEqual(lead.rowReason, lead.reason, "The lead story always keeps its reason")
        var previous = lead.reason
        for story in briefing.topStories {
            XCTAssertEqual(story.rowReason, story.reason == previous ? "" : story.reason)
            previous = story.reason
        }
        XCTAssertTrue(briefing.topStories.contains(where: \.repeatsReason))
    }

    func testHonestReasonsReflectFiredSignalsOnly() {
        let status = makeSource(id: "status-alpha", name: "Alpha Status", provider: .openai, kind: .officialStatus)
        let connectedTool = makeSource(id: "tool-alpha", name: "Tool Alpha", url: "https://github.com/org/tool-alpha/releases.atom", provider: .claude)
        let voice = makeSource(id: "voice-one", name: "Voice One", kind: .commentary)
        let press = makeSource(id: "discussion-one", name: "Press One", kind: .commentary)
        let context = NewsRankingContext(now: now, connectedProviders: [.openai, .claude])

        let activeConnected = NewsRanking.score(
            item: makeItem(id: "s1", title: "API errors", source: status, hoursAgo: 1, excerpt: "Status: Investigating."),
            source: status,
            context: context
        )
        XCTAssertEqual(NewsBriefing.reason(for: activeConnected, now: now), "Active incident \u{00B7} Connected tool")

        let multiSource = NewsRanking.score(
            item: makeItem(id: "m1", title: "Introducing Claude Opus 6.0", source: connectedTool, hoursAgo: 2),
            source: connectedTool,
            distinctSourceFamilies: 3,
            hasOfficialAndCommentary: true,
            context: context
        )
        XCTAssertEqual(NewsBriefing.reason(for: multiSource, now: now), "Official \u{00B7} Covered by 3 sources")

        let patchRun = NewsRanking.score(
            item: makeItem(id: "p1", title: "1.2.3", source: connectedTool, hoursAgo: 2, excerpt: "Bug fixes."),
            displayTitle: "Tool Alpha 1.2.1\u{2013}1.2.3 (3 patches)",
            source: connectedTool,
            patchCount: 3,
            context: context
        )
        XCTAssertEqual(NewsBriefing.reason(for: patchRun, now: now), "3 patches folded \u{00B7} Connected tool")

        let securityRelease = NewsRanking.score(
            item: makeItem(id: "sec1", title: "Sandbox security hardening", source: connectedTool, hoursAgo: 4, excerpt: "Fixes CVE-2026-8888."),
            source: connectedTool,
            context: context
        )
        XCTAssertEqual(NewsBriefing.reason(for: securityRelease, now: now), "Connected tool \u{00B7} Security update")

        let plainVoice = NewsRanking.score(
            item: makeItem(id: "v2", title: "Evaluation methodology notes", source: voice, hoursAgo: 4, excerpt: "Essay."),
            source: voice,
            context: context
        )
        XCTAssertEqual(NewsBriefing.reason(for: plainVoice, now: now), "Followed voice")

        let plainPress = NewsRanking.score(
            item: makeItem(id: "d1", title: "Industry roundup", source: press, hoursAgo: 4, excerpt: "Summary."),
            source: press,
            context: context
        )
        XCTAssertEqual(NewsBriefing.reason(for: plainPress, now: now), "Followed publication")

        let allReasons = [activeConnected, multiSource, patchRun, securityRelease, plainVoice, plainPress].map { NewsBriefing.reason(for: $0, now: now) }
        for reason in allReasons {
            let lower = reason.lowercased()
            XCTAssertFalse(lower.contains("recommended"))
            XCTAssertFalse(lower.contains("ai picked"))
            XCTAssertFalse(lower.contains("score"))
        }
    }

    @MainActor func testTodayPlanStaysStillDuringVisitAndRebuildsOnRefreshOrFollowChange() throws {
        let suite = "tokenroom.tests.today-plan." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let labA = try XCTUnwrap(FeedSource.catalog.first { $0.id == "openai-news" })
        let labB = try XCTUnwrap(FeedSource.catalog.first { $0.id == "gemini" })
        defaults.set([labA.id, labB.id], forKey: NewsStore.Keys.sources)
        defaults.set(FeedSource.catalog.map(\.id), forKey: NewsStore.Keys.knownSources)
        defaults.set([], forKey: NewsStore.Keys.vendors)
        defaults.set(Array(ModelFeed.defaultVendors), forKey: NewsStore.Keys.knownVendors)
        var cache = NewsCache()
        let leadItem = makeItem(id: "lead", title: "Introducing Nova 7.0 with major capabilities", source: labA, hoursAgo: 1)
        let secondItem = makeItem(id: "second", title: "Introducing Orion 4.0 for coding workflows", source: labB, hoursAgo: 2)
        cache.items[labA.id] = [leadItem]
        cache.items[labB.id] = [secondItem]
        cache.sourceChecks = [labA.id: .init(succeededAt: now), labB.id: .init(succeededAt: now)]
        let news = NewsStore(defaults: defaults, directory: nil, now: now, initialCache: cache,
                             fetch: { .init(cache: $0.cache, newModels: []) }, notify: { _, _, _ in })
        let library = NewsLibrary(directory: nil)
        let plan = NewsTodayPlan()

        let first = plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, now: now)
        XCTAssertEqual(plan.buildCount, 1)
        guard case .story(let firstLead) = first.lead else { return XCTFail("Expected story lead") }
        XCTAssertEqual(firstLead.item.id, "lead")

        library.markRead(id: firstLead.item.stableID, aliases: firstLead.item.aliasIDs)
        let afterReading = plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, now: now.addingTimeInterval(30))
        XCTAssertEqual(plan.buildCount, 1)
        XCTAssertEqual(afterReading, first)

        let afterNextVisit = plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, visitGeneration: 1, now: now.addingTimeInterval(45))
        XCTAssertEqual(plan.buildCount, 2)
        guard case .story(let nextVisitLead) = afterNextVisit.lead else { return XCTFail("Expected next visit lead") }
        XCTAssertEqual(nextVisitLead.item.id, "second")

        let afterRefresh = plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, visitGeneration: 1, refreshGeneration: 1, now: now.addingTimeInterval(60))
        XCTAssertEqual(plan.buildCount, 3)
        guard case .story(let refreshedLead) = afterRefresh.lead else { return XCTFail("Expected refreshed lead") }
        XCTAssertEqual(refreshedLead.item.id, "second")

        news.followedSources.remove(labB.id)
        let afterUnfollow = plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, visitGeneration: 1, refreshGeneration: 1, now: now.addingTimeInterval(90))
        XCTAssertEqual(plan.buildCount, 4)
        guard case .story(let remainingLead) = afterUnfollow.lead else { return XCTFail("Expected remaining lead") }
        XCTAssertEqual(remainingLead.item.id, "lead")
    }

    func testFollowingResultsFiltersSharedGroups() {
        let vendors = [("anthropic", "Anthropic"), ("openai", "OpenAI")]
        let all = NewsFollowingResults(vendorChoices: vendors)
        XCTAssertTrue(all.hasMatches(in: .all))
        XCTAssertTrue(all.hasMatches(in: .tools))
        XCTAssertTrue(all.hasMatches(in: .voices))
        XCTAssertTrue(all.hasMatches(in: .status))
        let narrow = NewsFollowingResults(vendorChoices: vendors, query: "Anthropic")
        XCTAssertTrue(narrow.hasMatches(in: .tools))
        XCTAssertEqual(narrow.labs.map(\.id), ["anthropic"])
        XCTAssertFalse(narrow.hasMatches(in: .status))
        XCTAssertEqual(NewsFollowingResults.initials(for: "Simon Willison"), "SW")
    }
}
