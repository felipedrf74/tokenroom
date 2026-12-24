import XCTest
@testable import Tokenroom

final class NewsClusteringTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSource(
        id: String,
        name: String,
        url: String = "https://example.org/rss.xml",
        provider: Provider? = nil,
        partOf: String? = nil,
        kind: NewsSourceKind = .officialAnnouncement
    ) -> FeedSource {
        FeedSource(id: id, name: name, url: URL(string: url)!, provider: provider, partOf: partOf, kind: kind)
    }

    private func makeItem(
        id: String,
        title: String,
        source: FeedSource,
        hoursAgo: Double,
        link: String? = nil,
        excerpt: String? = "Release notes.",
        referencedURLs: [URL]? = nil
    ) -> FeedItem {
        let date = now.addingTimeInterval(-hoursAgo * 3600)
        return FeedItem(
            id: id,
            title: title,
            link: link.flatMap(URL.init(string:)) ?? URL(string: "https://\(source.id).example/p/\(id)"),
            published: date,
            source: source.itemSource,
            sourceID: source.id,
            kind: source.kind,
            publisherPublishedAt: date,
            excerpt: excerpt,
            excerptIsPlainText: true,
            referencedURLs: referencedURLs
        )
    }

    func testCrossSourceLinkAndEntityClusteringAndPairedFamilyCount() {
        let lab = makeSource(id: "lab-alpha", name: "Lab Alpha", url: "https://lab-alpha.example/rss.xml", provider: .claude)
        let changelog = makeSource(id: "tool-alpha", name: "Tool Alpha", url: "https://github.com/org/tool-alpha/releases.atom", provider: .claude)
        let releases = makeSource(id: "tool-alpha-releases", name: "Tool Alpha Releases", url: "https://github.com/org/tool-alpha/releases.atom", provider: .claude, partOf: "tool-alpha")
        let voice = makeSource(id: "voice-one", name: "Voice One", url: "https://voice-one.example/feed.xml", kind: .commentary)

        let officialURL = URL(string: "https://lab-alpha.example/posts/claude-opus-6-0")!
        let official = makeItem(id: "o1", title: "Introducing Claude Opus 6.0", source: lab, hoursAgo: 6, link: officialURL.absoluteString)
        let logEntry = makeItem(id: "c1", title: "Claude Opus 6.0 in Tool Alpha", source: changelog, hoursAgo: 4)
        let comment = makeItem(id: "v1", title: "Notes on Claude Opus 6.0 system card", source: voice, hoursAgo: 2, referencedURLs: [officialURL])

        let names = NewsModelNames([ModelRelease(id: "anthropic/claude-opus-6.0", name: "Anthropic: Claude Opus 6.0", vendor: "anthropic", created: now)])
        let clusters = NewsClustering.fold([official, logEntry, comment], sources: [lab, changelog, releases, voice], names: names, now: now)
        XCTAssertEqual(clusters.count, 1)
        let cluster = clusters[0]
        XCTAssertEqual(cluster.shape, .crossSource)
        XCTAssertEqual(cluster.lead.id, "o1")
        XCTAssertEqual(cluster.distinctSourceFamilies, 3)
        XCTAssertTrue(cluster.hasOfficialAndCommentary)

        let pairedA = makeItem(id: "p1", title: "Introducing Claude Opus 6.0", source: changelog, hoursAgo: 3, link: officialURL.absoluteString)
        let pairedB = makeItem(id: "p2", title: "Introducing Claude Opus 6.0", source: releases, hoursAgo: 2, link: officialURL.absoluteString)
        let pairedClusters = NewsClustering.fold([pairedA, pairedB], sources: [changelog, releases], now: now)
        XCTAssertTrue(pairedClusters.allSatisfy { $0.distinctSourceFamilies == 1 })
    }

    func testHardVersionVetoAndMentionCounterexamples() {
        let pressA = makeSource(id: "voice-one", name: "Voice One", kind: .commentary)
        let pressB = makeSource(id: "voice-two", name: "Voice Two", kind: .commentary)

        let v55 = makeItem(id: "1", title: "Claude Opus 5.5 benchmarks and pricing review", source: pressA, hoursAgo: 4)
        let v56 = makeItem(id: "2", title: "Claude Opus 5.6 benchmarks and pricing review", source: pressB, hoursAgo: 2)
        let versionClusters = NewsClustering.fold([v55, v56], sources: [pressA, pressB], now: now)
        XCTAssertEqual(versionClusters.count, 2)

        let pyA = makeItem(id: "p1", title: "Support for Runtime 3.12", source: pressA, hoursAgo: 4)
        let pyB = makeItem(id: "p2", title: "Fix Runtime 3.12 startup", source: pressB, hoursAgo: 2)
        let pyClusters = NewsClustering.fold([pyA, pyB], sources: [pressA, pressB], now: now)
        XCTAssertEqual(pyClusters.count, 2)
    }

    func testThirdPartyAdoptionAndUnrelatedPassingLinkDoNotFalseMerge() {
        let labA = makeSource(id: "lab-a", name: "Lab A", provider: .claude)
        let toolB = makeSource(id: "tool-b", name: "Tool B", provider: .copilot)
        let voice = makeSource(id: "voice-one", name: "Voice One", kind: .commentary)

        let launchURL = URL(string: "https://lab-a.example/posts/company-update")!
        let companyPost = makeItem(id: "comp", title: "Introducing Lab A Campus", source: labA, hoursAgo: 5, link: launchURL.absoluteString)
        let longEssay = makeItem(
            id: "essay",
            title: "Coding Agents Built Overnight",
            source: voice,
            hoursAgo: 2,
            excerpt: String(repeating: "Long independent essay body text about coding agents. ", count: 15),
            referencedURLs: [launchURL]
        )
        let noFalseLink = NewsClustering.fold([companyPost, longEssay], sources: [labA, voice], now: now)
        XCTAssertEqual(noFalseLink.count, 2)

        let thirdParty = makeItem(id: "tp", title: "Claude Opus 6.0 now in Tool B", source: toolB, hoursAgo: 3)
        let roundup = makeItem(id: "rn", title: "[AINews] Claude Opus 6.0 ships with big eval gains", source: voice, hoursAgo: 2)
        let noThirdPartyAbsorb = NewsClustering.fold([thirdParty, roundup], sources: [toolB, voice], now: now)
        XCTAssertEqual(noThirdPartyAbsorb.count, 2)
    }

    func testSameProviderLaunchFoldingAndNoCrossProviderTitleMerge() {
        let labA = makeSource(id: "lab-a", name: "Lab A", provider: .openai)
        let appA = makeSource(id: "app-a", name: "App A", url: "https://app-a.example/releases.atom", provider: .openai)
        let labB = makeSource(id: "lab-b", name: "Lab B", provider: .claude)

        let blog = makeItem(id: "a", title: "Meet Starlight", source: labA, hoursAgo: 6)
        let changelog = makeItem(id: "b", title: "Starlight in the desktop app", source: appA, hoursAgo: 4)
        let other = makeItem(id: "c", title: "Starlight benchmark notes", source: labB, hoursAgo: 2)

        let clusters = NewsClustering.fold([blog, changelog, other], sources: [labA, appA, labB], now: now)
        XCTAssertEqual(clusters.count, 2)
        let merged = try! XCTUnwrap(clusters.first { $0.lead.id == "a" })
        XCTAssertEqual(merged.shape, .crossSource)
        XCTAssertEqual(merged.members.map(\.id), ["a", "b"])
        XCTAssertTrue(clusters.contains { $0.lead.id == "c" && $0.shape == .single })
    }

    @MainActor func testPatchRunFoldingGuardsAndUnreadOnNewPatch() {
        let cli = makeSource(id: "tool-forge", name: "Tool Forge", url: "https://github.com/org/tool-forge/releases.atom")

        let p355 = makeItem(id: "355", title: "2.1.355", source: cli, hoursAgo: 36, excerpt: "Fixed line wrapping.")
        let p356 = makeItem(id: "356", title: "2.1.356", source: cli, hoursAgo: 20, excerpt: "Fixed scroll offset.")
        let p357 = makeItem(id: "357", title: "2.1.357", source: cli, hoursAgo: 4, excerpt: "Fixed cursor blink.")
        let minor220 = makeItem(id: "220", title: "2.2.0", source: cli, hoursAgo: 2, excerpt: "Minor release.")
        let nextMinorPatch = makeItem(id: "221", title: "2.2.1", source: cli, hoursAgo: 1, excerpt: "Fixed minor typo.")
        let beta = makeItem(id: "beta", title: "2.1.358-beta.1", source: cli, hoursAgo: 1, excerpt: "Pre-release build.")

        let clusters = NewsClustering.fold([p355, p356, p357, minor220, nextMinorPatch, beta], sources: [cli], now: now)
        let patchRun = clusters.first { if case .patchRun = $0.shape { return true }; return false }
        XCTAssertNotNil(patchRun)
        XCTAssertEqual(patchRun?.displayTitle, "Tool Forge 2.1.355\u{2013}2.1.357 (3 patches)")
        XCTAssertEqual(patchRun?.lead.id, "357")
        XCTAssertEqual(patchRun?.members.map(\.id), ["357", "356", "355"])
        XCTAssertTrue(clusters.contains { $0.lead.id == "220" && $0.shape == .single })
        XCTAssertTrue(clusters.contains { $0.lead.id == "221" && $0.shape == .single })
        XCTAssertTrue(clusters.contains { $0.lead.id == "beta" && $0.shape == .single })

        let securityMiddle = makeItem(id: "356s", title: "2.1.356", source: cli, hoursAgo: 20, excerpt: "Fixes CVE-2026-4444 sandbox escape.")
        let broken = NewsClustering.fold([p355, securityMiddle, p357], sources: [cli], now: now)
        XCTAssertEqual(broken.count, 3)
        XCTAssertTrue(broken.allSatisfy { $0.shape == .single })

        let library = NewsLibrary(directory: nil)
        library.markAllRead(patchRun!.members)
        let p358 = makeItem(id: "358", title: "2.1.358", source: cli, hoursAgo: 0.5, excerpt: "Fixed tab focus.")
        let updated = NewsClustering.fold([p355, p356, p357, p358], sources: [cli], now: now)
        let updatedRun = try! XCTUnwrap(updated.first)
        XCTAssertEqual(updatedRun.lead.id, "358")
        XCTAssertFalse(library.isRead(id: updatedRun.lead.stableID, aliases: updatedRun.lead.aliasIDs))
    }

    func testMultiComponentStatusFoldingAndIsolationFromBlogs() {
        let status = makeSource(id: "status-alpha", name: "Alpha Status", kind: .officialStatus)
        let blog = makeSource(id: "lab-alpha", name: "Lab Alpha", kind: .officialAnnouncement)

        let items = [
            makeItem(id: "s1", title: "[Service A] Degraded latency on Model Nova", source: status, hoursAgo: 1, excerpt: "Status: Investigating"),
            makeItem(id: "s2", title: "[Service B] Degraded latency on Model Nova", source: status, hoursAgo: 1.05, excerpt: "Status: Investigating"),
            makeItem(id: "s3", title: "[Service C] Degraded latency on Model Nova", source: status, hoursAgo: 1.1, excerpt: "Status: Investigating"),
            makeItem(id: "s4", title: "[Service D] Degraded latency on Model Nova", source: status, hoursAgo: 1.15, excerpt: "Status: Investigating"),
            makeItem(id: "b1", title: "Degraded latency on Model Nova", source: blog, hoursAgo: 1, excerpt: "Blog post"),
        ]
        let clusters = NewsClustering.fold(items, sources: [status, blog], now: now)
        XCTAssertEqual(clusters.count, 2)
        let statusCluster = try! XCTUnwrap(clusters.first { $0.lead.kind == .officialStatus })
        XCTAssertEqual(statusCluster.displayTitle, "Degraded latency on Model Nova (4 components)")
        XCTAssertEqual(statusCluster.members.count, 4)
        if case .multiComponentStatus(let components) = statusCluster.shape {
            XCTAssertEqual(Set(components), ["Service A", "Service B", "Service C", "Service D"])
        } else {
            XCTFail("Expected multiComponentStatus shape")
        }
    }

    func testParserStripsVarAndUppercaseHTMLUsesContentFallbackAndFiltersCategory() throws {
        let statusXML = Data("""
        <feed xmlns="http://www.w3.org/2005/Atom"><entry>
        <id>inc-1</id><title>API latency</title><updated>2026-12-21T16:37:00Z</updated>
        <content type="html">&lt;p&gt;&lt;small&gt;Dec &lt;var data-var='date'&gt;21&lt;/var&gt;, &lt;var data-var='time'&gt;16:37&lt;/var&gt; UTC&lt;/small&gt;&lt;br&gt;&lt;strong&gt;Resolved&lt;/strong&gt; - Back to normal.&lt;/p&gt;</content>
        </entry></feed>
        """.utf8)
        let statusSource = makeSource(id: "status-test", name: "Status Test", kind: .officialStatus)
        let statusItem = try XCTUnwrap(FeedParser.read(statusXML, source: statusSource).items.first)
        XCTAssertFalse(statusItem.excerpt?.contains("<var") ?? true)
        XCTAssertEqual(NewsStatusParser.state(of: statusItem), .resolved)

        let wireXML = Data("""
        <rss><channel><item>
        <title>Agent release</title><link>https://wire.example/item1</link>
        <description><![CDATA[<A HREF="https://lab-alpha.example/launch"><IMG SRC="https://wire.example/img.jpg"></A><P>Summary text and <A HREF="javascript:alert(1)">bad</A> and <A HREF="https://wire.example/other">self</A> and <A HREF="https://root.example/">root</A>.</P>]]></description>
        </item></channel></rss>
        """.utf8)
        let wireSource = makeSource(id: "wire", name: "Wire", url: "https://wire.example/feed.xml", kind: .commentary)
        let wireItem = try XCTUnwrap(FeedParser.read(wireXML, source: wireSource).items.first)
        XCTAssertFalse(wireItem.excerpt?.contains("<A ") ?? true)
        XCTAssertFalse(wireItem.excerpt?.contains("<IMG") ?? true)
        XCTAssertEqual(wireItem.referencedURLs, [URL(string: "https://lab-alpha.example/launch")!])

        let changelogXML = Data("""
        <rss xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><item>
        <title>Tool CLI Release: 0.9.0</title>
        <description>0.9.0</description>
        <content:encoded><![CDATA[<h2>New Features</h2><ul><li>Added fast mode.</li></ul>]]></content:encoded>
        </item></channel></rss>
        """.utf8)
        let cliSource = makeSource(id: "cli", name: "Tool CLI", url: "https://tool.example/rss.xml")
        let cliItem = try XCTUnwrap(FeedParser.read(changelogXML, source: cliSource).items.first)
        XCTAssertTrue(cliItem.excerpt?.contains("Added fast mode.") == true)

        let catXML = Data("""
        <rss><channel>
        <item><title>Unrelated security item</title><pubDate>Wed, 23 Dec 2026 12:00:00 GMT</pubDate><category>Application Security</category></item>
        <item><title>Copilot feature</title><pubDate>Tue, 22 Dec 2026 12:00:00 GMT</pubDate><category>Copilot</category></item>
        </channel></rss>
        """.utf8)
        let filteredSource = FeedSource(id: "filtered", name: "Filtered", url: URL(string: "https://example.org/feed")!, requiresCategory: ["Copilot"])
        let parsed = FeedParser.read(catXML, source: filteredSource)
        XCTAssertEqual(parsed.items.map(\.title), ["Copilot feature"])
        XCTAssertEqual(parsed.items.first?.categories, ["Copilot"])

        var scanner = FeedStreamScanner(sources: [filteredSource])
        scanner.feed(catXML, newRange: 0..<catXML.count)
        XCTAssertFalse(scanner.isAborted)

        let legacyJSON = Data("""
        {"id":"legacy-1","title":"Old item","source":"Legacy"}
        """.utf8)
        let decoded = try JSONDecoder().decode(FeedItem.self, from: legacyJSON)
        XCTAssertNil(decoded.categories)
        XCTAssertNil(decoded.referencedURLs)
    }

    @MainActor func testRemovedDeadFeedOpensSafelyForExistingFollowers() throws {
        XCTAssertFalse(FeedSource.catalog.contains { $0.id == "claude-code-whats-new" })
        let suite = "tokenroom.tests.removed-feed." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["claude-code", "claude-code-whats-new"], forKey: NewsStore.Keys.sources)
        defaults.set(["claude-code", "claude-code-whats-new"], forKey: NewsStore.Keys.knownSources)
        defaults.set(now.timeIntervalSince1970, forKey: NewsStore.Keys.seenAt)

        var cache = NewsCache()
        cache.items["claude-code-whats-new"] = [FeedItem(id: "old", title: "Week 37", published: now, source: "Claude Code what's new")]
        cache.sourceChecks = ["claude-code-whats-new": .init(failedAt: now, failures: 5, isPermanent: true)]

        let store = NewsStore(
            defaults: defaults,
            directory: nil,
            now: now,
            initialCache: cache,
            fetch: { .init(cache: $0.cache, newModels: []) },
            notify: { _, _, _ in }
        )
        XCTAssertFalse(store.sources.contains { $0.id == "claude-code-whats-new" })
        XCTAssertNil(store.announcementProblem)
    }
}
