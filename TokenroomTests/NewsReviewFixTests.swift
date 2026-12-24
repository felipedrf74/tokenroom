import XCTest
@testable import Tokenroom

final class NewsReviewFixTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func source(_ id: String, name: String? = nil, url: String? = nil, provider: Provider? = nil, kind: NewsSourceKind = .officialAnnouncement) -> FeedSource {
        FeedSource(id: id, name: name ?? id, url: URL(string: url ?? "https://\(id).example/rss.xml")!, provider: provider, kind: kind)
    }

    private func tool(_ id: String, name: String? = nil, provider: Provider? = nil) -> FeedSource {
        source(id, name: name, url: "https://github.com/org/\(id)/releases.atom", provider: provider)
    }

    private func item(_ id: String, _ title: String, _ source: FeedSource, hoursAgo: Double = 2, updatedHoursAgo: Double? = nil, excerpt: String? = "Notes about the change.") -> FeedItem {
        let date = now.addingTimeInterval(-hoursAgo * 3600)
        return FeedItem(id: id, title: title, link: URL(string: "https://\(source.id).example/p/\(id)"), published: date, source: source.name,
                        sourceID: source.id, kind: source.kind, publisherPublishedAt: date,
                        updatedAt: updatedHoursAgo.map { now.addingTimeInterval(-$0 * 3600) }, excerpt: excerpt, excerptIsPlainText: true)
    }

    private func model(_ name: String, vendor: String, daysAgo: Double = 1) -> ModelRelease {
        ModelRelease(id: "\(vendor)/\(name.lowercased().replacingOccurrences(of: " ", with: "-"))", name: name, vendor: vendor,
                     created: now.addingTimeInterval(-daysAgo * 86_400), contextLength: 200_000, promptPrice: 2, completionPrice: 6, expires: nil)
    }

    private func briefing(_ items: [FeedItem], _ sources: [FeedSource], models: [ModelRelease] = [], at date: Date? = nil) -> NewsBriefing {
        NewsBriefing.build(models: models, retiring: [], announcements: items, sources: sources, context: NewsRankingContext(now: date ?? now, knownModels: models))
    }

    func testAnActiveIncidentIsMeasuredFromItsLastUpdate() {
        let status = source("status-alpha", kind: .officialStatus)
        for opened in [30.0, 120.0, 480.0] {
            let incident = item("inc", "Elevated errors", status, hoursAgo: opened, updatedHoursAgo: 1, excerpt: "Status: Investigating elevated errors.")
            let today = briefing([incident], [status])
            XCTAssertEqual(today.activeStatus.map(\.item.id), ["inc"], "Opened \(opened) h ago, updated an hour ago")
            XCTAssertEqual(today.activeStatus.first?.reason, "Active incident \u{00B7} Followed status")
        }
    }

    func testTheIncidentUpdatedLastLeadsWhicheverOpenedFirst() {
        let a = source("status-a", kind: .officialStatus), b = source("status-b", kind: .officialStatus), c = source("status-c", kind: .officialStatus)
        let today = briefing([
            item("old", "Errors", a, hoursAgo: 60, updatedHoursAgo: 0.5, excerpt: "Status: Identified."),
            item("mid", "Errors", b, hoursAgo: 8, excerpt: "Status: Identified."),
            item("low", "Errors", c, hoursAgo: 12, excerpt: "Status: Identified."),
        ], [a, b, c])
        XCTAssertEqual(today.activeStatus.map(\.item.id), ["old", "mid"])
        XCTAssertEqual(today.activeStatusOverflow, 1)
    }

    func testAnIncidentWhoseFeedWentSilentStopsBeingActive() {
        let status = source("status-alpha", kind: .officialStatus)
        let incident = item("inc", "Elevated errors", status, hoursAgo: 40, updatedHoursAgo: 30, excerpt: "Status: Investigating.")
        let quiet = briefing([incident], [status])
        XCTAssertTrue(quiet.activeStatus.isEmpty)
        XCTAssertEqual(quiet.recentStatus.map(\.item.id), ["inc"], "Unresolved, so it's still on Today")
        XCTAssertEqual(quiet.recentStatus.first?.reason, "Followed status \u{00B7} Last update 1d ago")
        XCTAssertTrue(briefing([incident], [status], at: now.addingTimeInterval(45 * 3600)).isEmpty, "Three days of silence and it's gone")
    }

    func testAnIncidentUpdatedOnlyInItsTextIsDatedByThatUpdate() throws {
        let status = source("status-alpha", kind: .officialStatus)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let opened = format.string(from: now.addingTimeInterval(-40 * 3600)), updated = format.string(from: now.addingTimeInterval(-3600))
        let xml = """
        <rss><channel><item><title>[Alpha API] Slow answers</title><link>https://status-alpha.example/i/1</link><guid>i1</guid>
        <description><![CDATA[<h3>Status: INVESTIGATING</h3><p>Severity: info</p><hr /><h4>Updates:</h4><div><p><strong>\(updated)</strong></p><h3>Monitoring</h3><p>Watching.</p></div><div><p><strong>\(opened)</strong></p><h3>Investigating</h3><p>Looking.</p></div>]]></description>
        <pubDate>\(opened)</pubDate></item></channel></rss>
        """
        let read = try XCTUnwrap(FeedParser.items(from: Data(xml.utf8), source: status).first)
        XCTAssertEqual(read.publisherPublishedAt, now.addingTimeInterval(-40 * 3600))
        XCTAssertEqual(read.updatedAt, now.addingTimeInterval(-3600))
        XCTAssertEqual(briefing([read], [status]).activeStatus.map(\.item.id), ["i1"])
    }

    func testAResolvedComponentDoesNotHideOneStillDown() throws {
        let status = source("status-alpha", kind: .officialStatus)
        let items = [
            item("s1", "[Chat] Slow answers", status, hoursAgo: 1, excerpt: "Status: Resolved"),
            item("s2", "[Images] Slow answers", status, hoursAgo: 1.05, excerpt: "Status: Investigating"),
            item("s3", "[Voice] Slow answers", status, hoursAgo: 1.1, excerpt: "Status: Investigating"),
            item("s4", "[Search] Slow answers", status, hoursAgo: 1.1, excerpt: "Status: Resolved"),
        ]
        let today = briefing(items, [status])
        XCTAssertEqual(today.activeStatus.map { Set($0.members.map(\.id)) }, [["s2", "s3"]])
        XCTAssertEqual(today.recentStatus.map { Set($0.members.map(\.id)) }, [["s1", "s4"]])
    }

    func testOneIncidentListedPerComponentStaysOpenWhileAnyComponentIs() {
        let status = source("status-alpha", kind: .officialStatus)
        let resolved = item("same", "[Chat] Slow answers", status, hoursAgo: 1, excerpt: "Status: Resolved")
        let open = item("same", "[Images] Slow answers", status, hoursAgo: 1, excerpt: "Status: Investigating")
        for entries in [[resolved, open], [open, resolved], [resolved, open, resolved]] {
            var cache = NewsCache()
            cache.items[status.id] = entries
            XCTAssertEqual(cache.announcements(from: [status]).map(\.title), ["[Images] Slow answers"])
        }
        var closed = resolved
        closed.title = open.title
        closed.updatedAt = now
        var cache = NewsCache()
        cache.items[status.id] = [open, closed]
        XCTAssertEqual(cache.announcements(from: [status]).map(NewsStatusParser.state), [.resolved], "The same entry again, later: its last word counts")
    }

    private func names(_ list: String...) -> NewsModelNames { NewsModelNames(list.map { model($0, vendor: "lab") }) }

    func testTheTierIsPartOfTheNameForEveryFamily() {
        let pairs = [
            ("Gemini 3 Pro", "Gemini 3 Flash"), ("Gemini 3 Flash", "Gemini 3 Flash-Lite"), ("Gemini Flash 3", "Gemini Flash 4"),
            ("Grok 5 mini", "Grok 5 heavy"), ("GPT-7 mini", "GPT-7 nano"), ("GPT-7", "GPT-7 mini"), ("Claude Opus 7", "Claude Sonnet 7"),
            ("Kimi K4 Turbo", "Kimi K4 Thinking"), ("DeepSeek V6 Pro", "DeepSeek V6 Mini"), ("GLM-7 Air", "GLM-7 Turbo"),
            ("Qwen5 Max", "Qwen5 Plus"), ("Llama 6 Scout", "Llama 6 Maverick"), ("Mistral Large 5", "Mistral Small 5"), ("Gemini-3-Pro", "Gemini-3-Flash"),
        ]
        for (one, other) in pairs {
            let known = names(one, other)
            let a = known.mentions(in: one).map(\.name), b = known.mentions(in: other).map(\.name)
            XCTAssertEqual(a.count, 1, one)
            XCTAssertEqual(b.count, 1, other)
            XCTAssertNotNil(a.first ?? nil, one)
            XCTAssertNotNil(b.first ?? nil, other)
            XCTAssertNotEqual(a, b, "\(one) and \(other)")
        }
        for (one, other) in [("Gemini 3 Pro", "gemini-3-pro"), ("Gemini 3 Flash", "Gemini Flash 3"), ("GPT-7 mini", "gpt-7-mini"), ("Claude 7 Opus", "Claude Opus 7"), ("Grok 5 mini", "grok-5-mini"),
                             ("Claude Opus 4.5", "Claude-Opus-4-5"), ("Claude Opus 4.5", "Opus 4-5"), ("Qwen5 Max", "Qwen 5 Max")] {
            XCTAssertEqual(names(one).mentions(in: other).map(\.name), [NewsModelNames.name(of: model(one, vendor: "lab"))], other)
        }
    }

    func testSiblingModelsKeepTheirOwnStories() {
        let google = source("lab-g", provider: .antigravity), xai = source("lab-x", provider: .grok), voice = source("voice-one", kind: .commentary)
        let sources = [google, xai, voice]
        for known in [NewsModelNames(), names("Gemini 3 Pro", "Gemini 3 Flash", "Grok 5 mini", "Grok 5 heavy")] {
            let siblings = NewsClustering.fold([
                item("g", "Introducing Gemini 3 Pro", google), item("gv", "Gemini 3 Flash first impressions", voice),
                item("x", "Introducing Grok 5 mini", xai), item("xv", "Grok 5 heavy first impressions", voice),
            ], sources: sources, names: known, now: now)
            XCTAssertEqual(siblings.count, 4)
        }
        let same = NewsClustering.fold([item("g", "Introducing Gemini 3 Pro", google), item("gv", "Gemini 3 Pro first impressions", voice)],
                                       sources: sources, names: names("Gemini 3 Pro"), now: now)
        XCTAssertEqual(same.map(\.members.count), [2], "The same tier still folds")
    }

    func testAModelTheListDoesNotHoldIsNeverTakenForOneItDoes() {
        let lab = source("lab-o", provider: .openai), tool = tool("app-o", provider: .openai), voice = source("voice-one", kind: .commentary)
        func count(_ one: String, _ other: String, from second: FeedSource, _ known: NewsModelNames) -> Int {
            NewsClustering.fold([item("a", one, lab), item("b", other, second)], sources: [lab, second], names: known, now: now).count
        }
        for (one, other) in [("GPT-7", "GPT-7 Luna"), ("GPT-7 Sol", "GPT-7 Astra"), ("GPT-7 Sol", "GPT-7 Sol Pro"), ("GPT-7 Sol", "GPT-7 Luna"), ("GPT-7", "GPT-7 pro"), ("GPT-7 Luna", "GPT-7 Terra")] {
            let known = names("GPT-7", "GPT-7 Sol", "GPT-7 Astra", "GPT-6 Sol Pro")
            XCTAssertEqual(count("Introducing \(one)", "\(other) first impressions", from: voice, known), 2, "\(one) and \(other)")
            XCTAssertEqual(count("Introducing \(one)", "\(other) in the desktop app", from: tool, known), 2, "\(one) and \(other)")
        }
        XCTAssertEqual(count("Introducing GPT Flash 7", "GPT Flash 8", from: tool, names()), 2, "The numbers differ")
    }

    func testOneModelsStoriesFoldWhateverFollowsItsName() {
        let openai = source("lab-o", provider: .openai), google = source("lab-g", provider: .antigravity), claude = source("lab-a", provider: .claude), voice = source("voice-one", kind: .commentary)
        let known = names("GPT-5", "GPT-5 Nano", "Gemini 3 Pro", "Claude Opus 4.5")
        for (lab, launch, post) in [
            (openai, "Introducing GPT-5", "GPT-5 coding benchmarks"), (google, "Introducing Gemini 3 Pro", "Gemini 3 Pro fast impressions"),
            (claude, "Introducing Claude Opus 4-5", "Claude-Opus-4-5 first impressions"),
        ] {
            XCTAssertEqual(NewsClustering.fold([item("a", launch, lab), item("b", post, voice)], sources: [lab, voice], names: known, now: now).count, 1, post)
        }
    }

    func testTheSameLinkAlwaysFolds() {
        let lab = source("lab-o", provider: .openai), voice = source("voice-one", kind: .commentary)
        var launch = item("a", "Introducing GPT-7", lab, hoursAgo: 100), post = item("b", "GPT-7 mini coding benchmarks", voice)
        launch.link = URL(string: "https://lab-o.example/index/gpt-7")
        post.link = launch.link
        for known in [names(), names("GPT-7", "GPT-7 mini")] {
            XCTAssertEqual(NewsClustering.fold([launch, post], sources: [lab, voice], names: known, now: now).count, 1)
        }
    }

    func testALaunchIsNamedOnlyForAModel() {
        let openai = source("lab-o", provider: .openai), google = source("lab-g", provider: .antigravity), claude = source("lab-a", provider: .claude), mistral = source("mistral-news")
        let listed = [model("OpenAI: o3", vendor: "openai"), model("Google: Gemini 3 Pro", vendor: "google"), model("Mistral: Mistral Large 5", vendor: "mistralai"), model("Google: Gemini Plum", vendor: "google")]
        func isLaunch(_ title: String, _ source: FeedSource, _ known: [ModelRelease]) -> Bool {
            NewsRanking.score(item: item("s", title, source), source: source, context: NewsRankingContext(now: now, knownModels: known)).signals.isModelLaunch
        }
        for (title, lab) in [
            ("Introducing OpenAI o3 and o4-mini", openai), ("Introducing o3", openai), ("Gemini 3 Pro: our most intelligent model yet", google),
            ("Introducing Mistral Large 5", mistral), ("Gemini Plum is now available", google),
        ] { XCTAssertTrue(isLaunch(title, lab, listed), title) }
        for (title, lab) in [("Introducing OpenAI GPT-5", openai), ("Introducing Google Gemini 3 Pro", google), ("Introducing Anthropic Claude Opus 7", claude)] {
            XCTAssertTrue(isLaunch(title, lab, []), title)
        }
        for title in ["Introducing Gemini coding assistant", "Introducing Gemini fast mode", "Gemini Plus is now available", "Introducing Gemini CLI 2", "How Gemini 3 Pro reads maps"] {
            XCTAssertFalse(isLaunch(title, google, listed), title)
        }
    }

    func testAModelThatLeadsTodayIsNotListedAgainUnderADatedID() {
        let one = model("Google: Gemini 3 Pro", vendor: "google", daysAgo: 0.1)
        var dated = model("Google: Gemini 3 Pro", vendor: "google", daysAgo: 0.2)
        dated.id += "-20261201"
        let today = briefing([], [], models: [one, dated])
        XCTAssertEqual(today.lead, .model(one))
        XCTAssertTrue(today.newModels.isEmpty)
    }

    func testTheNewestUpdateOfAnyComponentCountsForASharedIncident() {
        let status = source("status-alpha", kind: .officialStatus)
        for (state, stale, isActive) in [("Investigating", 25.0, true), ("Investigating", 75, true), ("Resolved", 75, false)] {
            let entries = [("[Chat] Slow answers", stale), ("[API] Slow answers", 1)].map {
                item("inc", $0.0, status, hoursAgo: 100, updatedHoursAgo: $0.1, excerpt: "Status: \(state)")
            }
            for order in [entries, entries.reversed()] {
                var cache = NewsCache()
                cache.items[status.id] = order
                let today = briefing(cache.announcements(from: [status]), [status])
                XCTAssertEqual((isActive ? today.activeStatus : today.recentStatus).map(\.item.id), ["inc"], "\(state), \(stale) h")
            }
        }
    }

    func testABareVersionTitleTakesNoModelFromItsNotes() {
        let cli = tool("tool-forge", name: "Tool Forge", provider: .claude), voice = source("voice-one", kind: .commentary)
        let release = item("r", "2.1.354", cli, excerpt: "New features: added Claude Opus 7 to the model picker for every plan.")
        let post = item("v", "Claude Opus 7 first impressions", voice)
        XCTAssertEqual(NewsClustering.fold([release, post], sources: [cli, voice], now: now).count, 2)
    }

    func testStatusReasonsNameOnlyTheState() {
        let status = source("status-alpha", kind: .officialStatus), context = NewsRankingContext(now: now)
        func reason(_ title: String, _ excerpt: String) -> String {
            NewsBriefing.reason(for: NewsRanking.score(item: item("s", title, status, excerpt: excerpt), source: status, context: context), now: now)
        }
        XCTAssertEqual(reason("Degraded performance on Grok 5 mini", "Status: Resolved. A deprecated security sandbox was retired."), "Followed status \u{00B7} Resolved 2h ago")
        XCTAssertEqual(reason("Elevated errors on Claude Opus 7", "Status: Investigating."), "Active incident \u{00B7} Followed status")
        XCTAssertEqual(reason("GPT-7 maintenance window", "Status: Scheduled for tonight."), "Followed status \u{00B7} Maintenance")
        XCTAssertEqual(reason("Errors on GPT-7", "We are reviewing logs."), "Followed status")
    }

    func testReasonsNameALaunchOnlyForALaunchTitle() {
        let lab = source("lab-a", provider: .claude), other = source("lab-b", provider: .copilot), press = source("voice-one", kind: .commentary)
        let context = NewsRankingContext(now: now)
        func reason(_ title: String, _ source: FeedSource, _ excerpt: String = "Notes.") -> String {
            NewsBriefing.reason(for: NewsRanking.score(item: item("s", title, source, excerpt: excerpt), source: source, context: context), now: now)
        }
        for title in ["Introducing Claude Opus 7", "Claude Opus 7 is now available", "Meet Claude Sonnet 7", "Claude Opus 7"] {
            XCTAssertEqual(reason(title, lab), "Followed official source \u{00B7} Model launch", title)
        }
        XCTAssertEqual(reason("Introducing GPT\u{2011}7 Cyber", source("lab-o", provider: .openai)), "Followed official source \u{00B7} Model launch", "Written with a non-breaking hyphen")
        for title in ["Introducing Lab A Campus", "How we evaluate Claude Opus 7", "Workspace controls", "Rolling out new billing"] {
            XCTAssertEqual(reason(title, lab, "Built with Claude Opus 7, now available."), "Followed official source", title)
        }
        XCTAssertEqual(reason("Claude Opus 7 is now available in Tool B", other), "Followed official source", "Another company's tool adding it isn't the launch")
        XCTAssertEqual(reason("Notes on the Claude Opus 7 system card", press), "Followed voice")
    }

    func testReasonsNameSecurityAndDeprecationOnlyForOfficialReleases() {
        let cli = tool("tool-forge"), lab = source("lab-a"), voice = source("voice-one", kind: .commentary)
        let context = NewsRankingContext(now: now)
        func reason(_ title: String, _ source: FeedSource, _ excerpt: String) -> String {
            NewsBriefing.reason(for: NewsRanking.score(item: item("s", title, source, excerpt: excerpt), source: source, context: context), now: now)
        }
        XCTAssertEqual(reason("1.4.3", cli, "Fixes CVE-2026-9001."), "Followed official source \u{00B7} Security update")
        XCTAssertEqual(reason("1.4.3", cli, "Fixed a vulnerability in the file picker."), "Followed official source \u{00B7} Security update")
        XCTAssertEqual(reason("1.5.0", cli, "The old config format is now deprecated."), "Followed official source \u{00B7} Deprecation notice")
        XCTAssertEqual(reason("Retiring the first image endpoint", lab, "Move by March."), "Followed official source \u{00B7} Deprecation notice")
        for (title, excerpt) in [("1.5.0", "Added sandbox options and a security panel."), ("1.5.1", "Exploits the cache better. Added a vulnerability scanner."), ("1.5.2", "Breaking changes to the theme file.")] {
            XCTAssertEqual(reason(title, cli, excerpt), "Followed official source", excerpt)
        }
        XCTAssertEqual(reason("Planning a retirement with agents", lab, "A security team tries it."), "Followed official source")
        XCTAssertEqual(reason("Fixing CVE-2026-9001 by hand", voice, "The deprecated path."), "Followed voice")
    }

    func testAStoryAboutOneModelLeavesItsSiblingsInNewModels() {
        let lab = source("lab-a", provider: .claude)
        let launch = item("l", "Introducing Claude Opus 7", lab, excerpt: "Faster than Claude Sonnet 7 on long tasks.")
        let today = briefing([launch], [lab], models: [model("Claude Opus 7", vendor: "anthropic"), model("Claude Sonnet 7", vendor: "anthropic"), model("Claude Haiku 7", vendor: "anthropic")])
        XCTAssertEqual(Set(today.newModels.map(\.name)), ["Claude Sonnet 7", "Claude Haiku 7"])
    }

    func testThreeModelsOfOneLabOnOneDayAllShowAfterTheOtherLabs() {
        let models = ["Grok 5", "Grok 5 mini", "Grok 5 heavy"].map { model($0, vendor: "x-ai") } + [model("DeepSeek V6", vendor: "deepseek", daysAgo: 3)]
        let lab = source("lab-a")
        let today = briefing([item("l", "Workspace controls", lab)], [lab], models: models)
        XCTAssertEqual(Set(today.newModels.map(\.name)), Set(models.map(\.name)))
        XCTAssertEqual(Set(today.newModels.prefix(2).map(\.vendor)), ["x-ai", "deepseek"], "One lab doesn't crowd out another")
    }

    func testAPatchRangeReadsFromTheLowestVersionToTheHighest() throws {
        let cli = tool("tool-forge", name: "Tool Forge")
        func patch(_ version: String, _ hoursAgo: Double) -> FeedItem { item(version, version, cli, hoursAgo: hoursAgo, excerpt: "Fixed spacing.") }
        let backport = try XCTUnwrap(NewsClustering.fold([patch("1.4.9", 3), patch("1.4.10", 9), patch("1.4.8", 20)], sources: [cli], now: now).first)
        XCTAssertEqual(backport.displayTitle, "Tool Forge 1.4.8\u{2013}1.4.10 (3 patches)")
        let together = try XCTUnwrap(NewsClustering.fold([patch("1.4.9", 3), patch("1.4.10", 3), patch("1.4.11", 3)], sources: [cli], now: now).first)
        XCTAssertEqual(together.displayTitle, "Tool Forge 1.4.9\u{2013}1.4.11 (3 patches)")
        XCTAssertEqual(together.lead.id, "1.4.11", "Released together, the highest version leads")
    }

    func testExcerptsCostNoMorePerXMLChunkThanSkippingThem() throws {
        let feed = source("lab-a")
        let body = String(repeating: "word &amp; ", count: 30_000)
        let xml = Data("<rss><channel><item><title>Release</title><link>https://lab-a.example/1</link><description>\(body)</description></item></channel></rss>".utf8)
        func cost(_ work: () -> Void) -> Double {
            (0..<3).map { _ in
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                work()
                return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
            }.min()!
        }
        XCTAssertEqual(FeedParser.read(xml, source: feed).items.first?.excerpt?.isEmpty, false)
        let skipped = cost { _ = FeedParser.parseSingleItem(xml, source: feed) }
        let captured = cost { _ = FeedParser.read(xml, source: feed) }
        XCTAssertLessThan(captured / skipped, 5, "Processor time against the same document without its excerpt")
    }

    @MainActor private func newsStore(_ cache: NewsCache, sources: [FeedSource], fetch: @escaping @Sendable (NewsFetcher.Request) async -> NewsFetcher.Result) throws -> (NewsStore, () -> Void) {
        let suite = "tokenroom.tests.review-fix." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(sources.filter { $0.kind == .officialAnnouncement }.map(\.id), forKey: NewsStore.Keys.sources)
        defaults.set(FeedSource.catalog.map(\.id), forKey: NewsStore.Keys.knownSources)
        defaults.set(sources.filter { $0.kind == .officialStatus }.map(\.id), forKey: NewsStore.Keys.status)
        defaults.set(now.timeIntervalSince1970, forKey: NewsStore.Keys.seenAt)
        let store = NewsStore(defaults: defaults, directory: nil, now: now, initialCache: cache, fetch: fetch, notify: { _, _, _ in })
        return (store, { defaults.removePersistentDomain(forName: suite) })
    }

    private func catalog(_ id: String) throws -> FeedSource {
        try XCTUnwrap((FeedSource.catalog + NewsStatusSource.catalog).first { $0.id == id })
    }

    @MainActor func testACheckThatBroughtNothingNewLeavesTodayAlone() async throws {
        let one = try catalog("openai-news"), two = try catalog("gemini")
        var cache = NewsCache()
        cache.items = [one.id: [item("lead", "Workspace controls", one, hoursAgo: 1)], two.id: [item("second", "Notebook sharing", two, hoursAgo: 2)]]
        cache.sourceChecks = [one.id: .init(succeededAt: now), two.id: .init(succeededAt: now)]
        cache.modelsFetchedAt = now
        cache.announcementsFetchedAt = now
        let late = item("late", "Third story", two, hoursAgo: 90)
        let bringsStory = LockedFlag()
        let (news, clean) = try newsStore(cache, sources: [one, two]) { request in
            var cache = request.cache
            cache.modelsFetchedAt = request.now
            cache.announcementsFetchedAt = request.now
            cache.sourceChecks = cache.sourceChecks?.mapValues { _ in .init(succeededAt: request.now) }
            if bringsStory.value { cache.items[two.id]?.append(late) }
            return .init(cache: cache, newModels: [])
        }
        defer { clean() }
        let library = NewsLibrary(directory: nil), plan = NewsTodayPlan()
        func today(_ minutes: Double, visit: Int = 0) -> NewsBriefing {
            plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, visitGeneration: visit, now: now.addingTimeInterval(minutes * 60))
        }
        let first = today(0)
        guard case .story(let lead) = first.lead else { return XCTFail("Expected a story") }
        XCTAssertEqual(lead.item.id, "lead")
        library.markRead(id: lead.item.stableID, aliases: lead.item.aliasIDs)

        await news.refresh(maxAge: 0, preferences: AlertPreferences(), notifies: false, now: now.addingTimeInterval(300))
        XCTAssertEqual(news.cache.modelsFetchedAt, now.addingTimeInterval(300))
        XCTAssertEqual(today(5), first)
        XCTAssertEqual(plan.buildCount, 1)

        bringsStory.value = true
        await news.refresh(maxAge: 0, preferences: AlertPreferences(), notifies: false, now: now.addingTimeInterval(600))
        let withLate = today(10)
        XCTAssertEqual(plan.buildCount, 2)
        guard case .story(let kept) = withLate.lead else { return XCTFail("Expected a story") }
        XCTAssertEqual(kept.item.id, "lead", "Read during this visit, so it keeps its place until the next")
        guard case .story(let next) = today(11, visit: 1).lead else { return XCTFail("Expected a story") }
        XCTAssertEqual(next.item.id, "second", "The next visit knows it was read")
    }

    @MainActor func testIncidentsAgeAndResolveDuringAVisitWithoutMovingStories() async throws {
        let lab = try catalog("openai-news"), other = try catalog("gemini"), status = try catalog("status-claude")
        var cache = NewsCache()
        cache.items = [
            lab.id: [item("a", "Workspace controls", lab, hoursAgo: 1)], other.id: [item("b", "Notebook sharing", other, hoursAgo: 2)],
            status.id: [item("inc", "Slow answers", status, hoursAgo: 40, updatedHoursAgo: 23, excerpt: "Status: Investigating.")],
        ]
        cache.sourceChecks = [lab.id: .init(succeededAt: now), other.id: .init(succeededAt: now), status.id: .init(succeededAt: now)]
        cache.modelsFetchedAt = now
        cache.announcementsFetchedAt = now
        let resolved = item("inc", "Slow answers", status, hoursAgo: 40, updatedHoursAgo: 0, excerpt: "Status: Resolved.")
        let (news, clean) = try newsStore(cache, sources: [lab, other, status]) { request in
            var cache = request.cache
            cache.items[status.id] = [resolved]
            return .init(cache: cache, newModels: [])
        }
        defer { clean() }
        let library = NewsLibrary(directory: nil), plan = NewsTodayPlan()
        func today(_ hours: Double) -> NewsBriefing {
            plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, now: now.addingTimeInterval(hours * 3600))
        }
        let first = today(0)
        XCTAssertEqual(first.activeStatus.map(\.item.id), ["inc"])
        library.markAllRead([cache.items[lab.id]![0]])
        let later = today(2)
        XCTAssertTrue(later.activeStatus.isEmpty, "Its last update is over a day old")
        XCTAssertEqual(later.recentStatus.first?.reason, "Followed status \u{00B7} Last update 1d ago")
        XCTAssertEqual(today(28).recentStatus.first?.reason, "Followed status \u{00B7} Last update 2d ago", "The words age too")
        XCTAssertEqual(later.lead, first.lead)
        XCTAssertEqual(later.topStories, first.topStories)

        await news.refresh(maxAge: 0, preferences: AlertPreferences(), notifies: false, now: now)
        XCTAssertEqual(today(0).recentStatus.first?.reason, "Followed status \u{00B7} Resolved just now", "Same incident, new state")
        XCTAssertEqual(today(0).lead, first.lead)
    }

    @MainActor func testToolsThatFinishLoadingJoinTodayOnce() throws {
        let one = try catalog("openai-news"), two = try catalog("claude-code"), three = try catalog("cursor")
        var cache = NewsCache()
        cache.items = [one.id: [item("o", "Workspace controls", one, hoursAgo: 1)], two.id: [item("c", "Terminal tips", two, hoursAgo: 2)], three.id: [item("u", "Editor themes", three, hoursAgo: 3)]]
        let (news, clean) = try newsStore(cache, sources: [one, two, three]) { .init(cache: $0.cache, newModels: []) }
        defer { clean() }
        let library = NewsLibrary(directory: nil), plan = NewsTodayPlan()
        func connected(_ providers: Set<String>, loaded: Bool, visit: Int = 0) -> Set<String> {
            let today = plan.briefing(for: news, library: library, suggestedProviders: providers, providersLoaded: loaded, limits: .mac, visitGeneration: visit, now: now)
            return Set(today.orderedEntries.compactMap { if case .story(let story) = $0, story.signals.isConnectedSource { story.item.id } else { nil } })
        }
        XCTAssertEqual(connected(["claude"], loaded: false), ["c"])
        XCTAssertEqual(connected(["claude", "cursor"], loaded: false), ["c"], "Still loading, so nothing moves")
        XCTAssertEqual(plan.buildCount, 1)
        XCTAssertEqual(connected(["claude", "openai"], loaded: true), ["c", "o"])
        XCTAssertEqual(plan.buildCount, 2)
        XCTAssertEqual(connected(["claude", "openai", "cursor"], loaded: true), ["c", "o"], "Complete once, then still")
        XCTAssertEqual(connected(["claude"], loaded: false), ["c", "o"])
        XCTAssertEqual(connected(["claude"], loaded: true), ["c", "o"])
        XCTAssertEqual(plan.buildCount, 2)
        XCTAssertEqual(connected(["claude", "cursor"], loaded: true, visit: 1), ["c", "u"], "The next visit starts from the tools of that moment")
    }

    @MainActor func testAnIncidentResolvedOnlyInItsObservedUpdatesLeavesActive() async throws {
        let status = try catalog("status-claude")
        var active = item("inc", "Slow answers", status, hoursAgo: 1, updatedHoursAgo: 0.5, excerpt: nil)
        active.observedUpdates = [.init(date: now.addingTimeInterval(-1800), excerpt: "Status: Investigating")]
        var resolved = active
        resolved.observedUpdates = [.init(date: now.addingTimeInterval(-1800), excerpt: "Status: Resolved")]
        var cache = NewsCache()
        cache.items = [status.id: [active]]
        let after = resolved
        let (news, clean) = try newsStore(cache, sources: [status]) { request in
            var cache = request.cache
            cache.items[status.id] = [after]
            return .init(cache: cache, newModels: [])
        }
        defer { clean() }
        let library = NewsLibrary(directory: nil), plan = NewsTodayPlan()
        func today() -> NewsBriefing { plan.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, now: now) }
        XCTAssertEqual(today().activeStatus.map(\.item.id), ["inc"])
        await news.refresh(maxAge: 0, preferences: AlertPreferences(), notifies: false, now: now)
        XCTAssertTrue(today().activeStatus.isEmpty)
        XCTAssertEqual(today().recentStatus.map(\.item.id), ["inc"])
    }

    @MainActor func testANewInstallKeepsEveryFeedAtItsSecondLaunch() throws {
        let suite = "tokenroom.tests.review-install." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let every = Set(FeedSource.catalog.map(\.id))
        for launch in 1...3 {
            let news = NewsRuntime.liveNewsStore(defaults: defaults, directory: nil)
            XCTAssertEqual(news.followedSources, every, "Launch \(launch)")
        }
    }

    @MainActor func testSearchingPicksCoversEveryPick() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let listings = (0..<40).map { index in
            SkillListing(owner: "maker-\(index)", slug: "thing\(index)x", name: "Thing\(index)x", summary: "Handles subject\(index) work number\(index) kind\(index) part\(index) for code step\(index) goal\(index)",
                         version: nil, updatedAt: .now, downloads: 9_000, stars: 40, requirements: [], sourceRank: 1, installs: 600, categories: ["development"], topics: nil)
        }
        let saved = ["downloads": SkillsStore.Saved(items: listings, checkedAt: .now)]
        try RelayEnvelope.encoder.encode(saved).write(to: folder.appendingPathComponent(SkillsStore.cacheFileName))
        let skills = SkillsStore(directory: folder)
        XCTAssertEqual(skills.curated.skills.count, 40)
        XCTAssertEqual(SkillFormatting.filteredRows(in: skills, category: nil, query: " ").count, SkillSelection.limit)
        for pick in skills.curated.skills {
            XCTAssertEqual(SkillFormatting.filteredRows(in: skills, category: nil, query: pick.listing.name).map(\.id), [pick.id])
        }
    }

    func testCompactCatalogKeepsAllOpenRouterModelsAndOlderCacheOpensWithoutIt() async throws {
        let entries = (0..<65).map { i in
            let expires = i == 62 ? #","expiration_date":"2026-12-30""# : ""
            return #"{"id":"lab/model-\#(i)","name":"Lab: Model \#(i)","created":\#(1_790_000_000 - i * 3600)\#(expires)}"#
        } + [#"{"id":"lab/model-0:batch","name":"Lab: Model 0 (batch)","created":1790000000}"#]
        let payload = Data(#"{"data":[\#(entries.joined(separator: ","))]}"#.utf8)
        let parsed = try ModelFeed.catalog(from: payload)
        XCTAssertEqual(parsed.releases.count, ModelFeed.newestLimit + 1)
        XCTAssertEqual(parsed.names.count, 65)
        XCTAssertTrue(parsed.names.contains(ModelName(name: "Lab: Model 64", vendor: "lab")))

        let older = Data(#"{"models":[{"id":"openai/gpt-5","name":"OpenAI: GPT-5","vendor":"openai","created":1790000000}],"modelState":{"seenIDs":[]},"items":{},"validators":{}}"#.utf8)
        let decoded = try RelayEnvelope.decoder.decode(NewsCache.self, from: older)
        XCTAssertNil(decoded.modelNames)
        XCTAssertEqual(decoded.knownModelNames, [ModelName(name: "OpenAI: GPT-5", vendor: "openai")])

        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }
        StubURLProtocol.reset()
        StubURLProtocol.handler = { _ in (200, payload) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: config))
        let refreshed = await NewsFetcher.refresh(NewsCache(), sources: [], following: [], now: now)
        XCTAssertEqual(refreshed.cache.modelNames?.count, 65)
        XCTAssertEqual(refreshed.cache.knownModelNames.count, 65)
    }

    func testOrdinaryWordsCapitalizedWordsAndSentenceEndsKeepTheModelName() {
        let openai = source("lab-o", provider: .openai), google = source("lab-g", provider: .antigravity)
        let claude = source("lab-a", provider: .claude), xai = source("lab-x", provider: .grok), voice = source("voice-one", kind: .commentary)
        let known = NewsModelNames(catalog: [
            .init(name: "OpenAI: GPT-5", vendor: "openai"), .init(name: "OpenAI: GPT-4o", vendor: "openai"),
            .init(name: "OpenAI: GPT-4o Search Preview", vendor: "openai"),
            .init(name: "Google: Gemini 3 Pro", vendor: "google"), .init(name: "Google: Nano Banana Pro (Gemini 3 Pro Image)", vendor: "google"),
            .init(name: "Anthropic: Claude Opus 4.5", vendor: "anthropic"),
            .init(name: "xAI: Grok 4.1", vendor: "x-ai"), .init(name: "xAI: Grok 4.1 Fast", vendor: "x-ai"), .init(name: "xAI: Grok Code Fast 1", vendor: "x-ai"),
            .init(name: "DeepSeek: DeepSeek Chat", vendor: "deepseek"), .init(name: "MoonshotAI: Kimi K2 Thinking", vendor: "moonshotai"),
        ])
        for (lab, a, b) in [
            (google, "Introducing Gemini 3 Pro", "Gemini 3 Pro fast impressions"),
            (openai, "Introducing GPT-5", "GPT-5 code benchmarks"),
            (claude, "Introducing Claude Opus 4.5", "Claude Opus 4.5 chat review"),
            (openai, "Introducing GPT-5", "GPT-5 thinking review"),
            (openai, "Introducing GPT-5", "GPT-5 search benchmarks"),
            (openai, "Introducing GPT-5", "GPT-5 System Card"),
            (google, "Introducing Gemini 3 Pro", "Gemini 3 Pro First Impressions"),
            (claude, "Introducing Claude Opus 4.5", "Claude Opus 4.5 Is Now Available"),
            (google, "Introducing Gemini 3 Pro", "We just launched Gemini 3 Pro. Today it rolls out to every developer."),
        ] {
            XCTAssertEqual(NewsClustering.fold([item("a", a, lab), item("b", b, voice)], sources: [lab, voice], names: known, now: now).count, 1, b)
        }
        for (lab, a, b) in [
            (google, "Introducing Gemini 3 Pro", "Gemini 3 Pro Image first impressions"),
            (xai, "Introducing Grok 4.1", "Grok 4.1 Fast review"),
            (openai, "Introducing GPT-4o", "GPT-4o Search review"),
            (openai, "Introducing GPT-5", "GPT-5 mini benchmarks"),
            (openai, "Introducing GPT-5", "GPT-5 2 benchmarks"),
        ] {
            XCTAssertEqual(NewsClustering.fold([item("a", a, lab), item("b", b, voice)], sources: [lab, voice], names: known, now: now).count, 2, b)
        }
        let release = model("Google: Gemini 3 Pro", vendor: "google")
        let story = item("s", "Major update today", google, excerpt: "We just launched Gemini 3 Pro. Today it rolls out.")
        let today = NewsBriefing.build(models: [release], retiring: [], announcements: [story], sources: [google],
                                       context: NewsRankingContext(now: now, names: known))
        XCTAssertTrue(today.newModels.isEmpty)
    }

    func testBuiltInFamiliesPreviewDatesAndOfficialLinkFolding() {
        let openai = source("lab-o", provider: .openai), google = source("lab-g", provider: .antigravity)
        let claude = source("lab-a", provider: .claude), mistral = source("mistral-news")
        let minimax = source("minimax-blog", provider: .minimax), voice = source("voice-one", kind: .commentary)
        let empty = NewsModelNames()
        for (lab, title) in [
            (openai, "Introducing OpenAI o3"), (openai, "Introducing o4-mini"), (openai, "Introducing GPT-4o"),
            (openai, "GPT-4o-mini is now available"), (claude, "Introducing Claude 3.7 Sonnet"), (claude, "Introducing Claude 4"),
            (google, "Introducing Gemini Flash 3"), (mistral, "Introducing Mistral Large 5"), (minimax, "Introducing MiniMax M2"),
        ] {
            XCTAssertTrue(NewsRanking.score(item: item("l", title, lab), source: lab, context: NewsRankingContext(now: now, names: empty)).signals.isModelLaunch, title)
        }
        for (lab, a, b) in [
            (claude, "Introducing Claude 3.7 Sonnet", "Sonnet 3.7 benchmarks"),
            (claude, "Introducing Claude 4", "Claude 4 first impressions"),
            (google, "Introducing Gemini 3 Pro", "Gemini 3 Pro Preview benchmarks"),
            (google, "Introducing Gemini 2.5 Pro", "Gemini 2.5 Pro Preview 06-05 review"),
            (openai, "Introducing GPT-4o", "GPT-4o (2024-11-20) review"),
            (mistral, "Introducing Mistral Large 3", "Mistral Large 3 2512 benchmarks"),
        ] {
            XCTAssertEqual(NewsClustering.fold([item("a", a, lab), item("b", b, voice)], sources: [lab, voice], names: empty, now: now).count, 1, b)
        }
        let officialURL = URL(string: "https://lab-g.example/posts/gemini-plum")!
        var plumLaunch = item("a", "Introducing Gemini Plum", google, excerpt: "Announcing our model.")
        plumLaunch.link = officialURL
        var plumPost = item("b", "Gemini Plum first impressions", voice, excerpt: String(repeating: "Long independent analysis text. ", count: 20))
        plumPost.referencedURLs = [officialURL]
        XCTAssertEqual(NewsClustering.fold([plumLaunch, plumPost], sources: [google, voice], names: empty, now: now).count, 1)

        var proLaunch = item("p1", "Introducing Gemini 3 Pro", google)
        proLaunch.link = officialURL
        var flashPost = item("p2", "Gemini 3 Flash review", voice, excerpt: String(repeating: "Long independent analysis text. ", count: 20))
        flashPost.referencedURLs = [officialURL]
        XCTAssertEqual(NewsClustering.fold([proLaunch, flashPost], sources: [google, voice], names: empty, now: now).count, 2)
    }

    func testGenericNamesRequireTheirVendor() {
        let openai = source("lab-o", provider: .openai), cohere = source("cohere-blog"), stepfun = source("stepfun-blog")
        let perplexity = source("perplexity-blog"), acme = source("acme-blog"), voice = source("voice-one", kind: .commentary)
        let known = NewsModelNames(catalog: [
            .init(name: "Cohere: Command A", vendor: "cohere"), .init(name: "StepFun: Step 3", vendor: "stepfun"),
            .init(name: "Perplexity: Deep Research", vendor: "perplexity"), .init(name: "Acme: v2", vendor: "acme"),
        ])
        for (a, b) in [
            ("How to command a fleet of coding agents", "Why you should command a single agent first"),
            ("Step 3: configure your sandbox", "Step 3 in our security guide"),
            ("Introducing deep research workflows", "Deep research tips for teams"),
            ("Announcing MCP v2 specification", "MCP v2 migration guide"),
        ] {
            XCTAssertEqual(NewsClustering.fold([item("a", a, openai), item("b", b, voice)], sources: [openai, voice], names: known, now: now).count, 2, a)
            XCTAssertFalse(NewsRanking.score(item: item("l", a, openai), source: openai, context: NewsRankingContext(now: now, names: known)).signals.isModelLaunch, a)
        }
        for (lab, a, b) in [
            (cohere, "Introducing Cohere Command A", "Cohere Command A benchmarks"),
            (stepfun, "Introducing StepFun Step 3", "StepFun Step 3 review"),
            (perplexity, "Introducing Perplexity Deep Research", "Perplexity Deep Research evals"),
            (acme, "Introducing Acme v2", "Acme v2 benchmarks"),
        ] {
            XCTAssertEqual(NewsClustering.fold([item("a", a, lab), item("b", b, voice)], sources: [lab, voice], names: known, now: now).count, 1, a)
            XCTAssertTrue(NewsRanking.score(item: item("l", a, lab), source: lab, context: NewsRankingContext(now: now, names: known)).signals.isModelLaunch, a)
        }
    }

    @MainActor func testModelNamesStayFixedForAVisitUntilExplicitRefreshOrNewVisit() async throws {
        let google = try catalog("gemini")
        let voice = try XCTUnwrap(NewsVoice.catalog.compactMap(\.feed).first { $0.id == "voice-simonw" })
        var cache = NewsCache()
        let launch = item("plum", "Introducing Gemini Plum", google, hoursAgo: 2)
        let comment = item("plum-v", "Gemini Plum first impressions", voice, hoursAgo: 1)
        cache.items = [google.id: [launch], voice.id: [comment]]
        cache.sourceChecks = [google.id: .init(succeededAt: now), voice.id: .init(succeededAt: now)]
        cache.announcementsFetchedAt = now
        let late = item("late", "Notebook sharing", google, hoursAgo: 6)
        let plumModel = model("Google: Gemini Plum", vendor: "google", daysAgo: 0.5)
        let suite = "tokenroom.tests.visit-names." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([google.id], forKey: NewsStore.Keys.sources)
        defaults.set(FeedSource.catalog.map(\.id), forKey: NewsStore.Keys.knownSources)
        defaults.set([voice.id], forKey: NewsStore.Keys.voices)
        defaults.set(now.timeIntervalSince1970, forKey: NewsStore.Keys.seenAt)
        let news = NewsStore(defaults: defaults, directory: nil, now: now, initialCache: cache, fetch: { request in
            var updated = request.cache
            updated.models = [plumModel]
            updated.modelNames = [ModelName(name: "Google: Gemini Plum", vendor: "google")]
            updated.modelsFetchedAt = request.now
            updated.items[google.id]?.append(late)
            return .init(cache: updated, newModels: [])
        }, notify: { _, _, _ in })
        let library = NewsLibrary(directory: nil), planA = NewsTodayPlan(), planB = NewsTodayPlan()

        func plumStory(in briefing: NewsBriefing) -> NewsBriefingStory? {
            briefing.orderedEntries.compactMap { if case .story(let s) = $0, s.item.id == "plum" { s } else { nil } }.first
        }

        let startA = planA.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, now: now)
        let startB = planB.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, now: now)
        XCTAssertEqual(plumStory(in: startA)?.signals.isModelLaunch, false)
        XCTAssertEqual(plumStory(in: startA)?.members.count, 1)
        XCTAssertEqual(plumStory(in: startB)?.members.count, 1)

        await news.refresh(maxAge: 0, preferences: AlertPreferences(), notifies: false, now: now.addingTimeInterval(300))

        let midVisit = planA.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, now: now.addingTimeInterval(300))
        XCTAssertEqual(plumStory(in: midVisit)?.signals.isModelLaunch, false, "Background refresh keeps the visit's start names")
        XCTAssertEqual(plumStory(in: midVisit)?.members.count, 1)

        let explicitRefresh = planA.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, refreshGeneration: 1, now: now.addingTimeInterval(300))
        XCTAssertEqual(plumStory(in: explicitRefresh)?.signals.isModelLaunch, true, "Explicit refresh takes the new names")
        XCTAssertEqual(plumStory(in: explicitRefresh)?.members.count, 2)

        let newVisit = planB.briefing(for: news, library: library, suggestedProviders: [], limits: .mac, visitGeneration: 1, now: now.addingTimeInterval(300))
        XCTAssertEqual(plumStory(in: newVisit)?.signals.isModelLaunch, true, "A new visit takes the new names")
        XCTAssertEqual(plumStory(in: newVisit)?.members.count, 2)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
