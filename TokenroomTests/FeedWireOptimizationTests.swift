import XCTest
@testable import Tokenroom

final class FeedWireOptimizationTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        TokenroomHTTP.overrideSession(nil)
        StubURLProtocol.reset()
        ChunkedWireProtocol.reset()
        ConcurrencyProbeProtocol.reset()
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        Calendar.gregorianUTC.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private static func rfc822(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }

    private static func iso8601(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter.string(from: date)
    }

    private func syntheticCodexRSS(itemCount: Int, paddingBytes: Int, ascending: Bool = false) -> Data {
        let base = utc(2026, 11, 20, 12)
        // Multi-byte UTF-8 padding (em-dash + CJK + emoji) and decoy XML inside CDATA/comments
        let utf8Filler = String(repeating: "Release notes — 更新 🚀 ", count: max(1, paddingBytes / 24))
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<rss version=\"2.0\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><channel><title>Changelog</title>\n"
        xml += "<!-- <item><title>Comment decoy</title><link>https://learn.chatgpt.com/docs/changelog#codex-decoy</link></item> -->\n"
        for i in 0..<itemCount {
            let step = ascending ? i : (itemCount - 1 - i)
            let date = base.addingTimeInterval(Double(step) * 3600)
            let isCodex = i % 2 == 0
            let slug = isCodex ? "codex-\(i)" : "chatgpt-\(i)"
            xml += """
            <item>
              <guid isPermaLink="false">entry-\(i)</guid>
              <title>Update \(i) — \(isCodex ? "Codex" : "ChatGPT")</title>
              <link>https://learn.chatgpt.com/docs/changelog#\(slug)</link>
              <pubDate>\(Self.rfc822(date))</pubDate>
              <description><![CDATA[<p>Decoy </item> inside CDATA.</p><p>\(utf8Filler)</p>]]></description>
            </item>
            """
        }
        xml += "</channel></rss>"
        return Data(xml.utf8)
    }

    private func syntheticAtomReleases(entryCount: Int, paddingBytes: Int) -> Data {
        let base = utc(2026, 11, 20, 12)
        let filler = String(repeating: "Changelog line with details. ", count: max(1, paddingBytes / 29))
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Releases</title>\n"
        for i in 0..<entryCount {
            let date = base.addingTimeInterval(Double(entryCount - 1 - i) * 3600)
            let title: String
            if i % 3 == 0 {
                title = "v1.\(entryCount - i).0-alpha.1"
            } else if i % 3 == 1 {
                title = "github-v1.\(entryCount - i).0"
            } else {
                title = "v1.\(entryCount - i).0"
            }
            xml += """
            <entry>
              <id>tag:example,2026:release/\(i)</id>
              <title>\(title)</title>
              <link rel="alternate" href="https://github.com/example/tool/releases/tag/\(title)"/>
              <updated>\(Self.iso8601(date))</updated>
              <content type="html">&lt;p&gt;\(filler)&lt;/p&gt;</content>
            </entry>
            """
        }
        xml += "</feed>"
        return Data(xml.utf8)
    }

    func testStreamingEarlyStopOnLargeCodexStyleRSSMatchesFullParseAndSavesWireBytes() async {
        let fullBody = syntheticCodexRSS(itemCount: 200, paddingBytes: 6_000)
        XCTAssertGreaterThan(fullBody.count, 1_200_000, "Synthetic feed should be large enough to verify streaming early-stop")

        let source = FeedSource(
            id: "codex-changelog",
            name: "ChatGPT & Codex",
            url: URL(string: "https://learn.chatgpt.com/docs/changelog/rss.xml")!,
            provider: .openai,
            linkContains: "#codex-",
            sizeLimit: 8 * 1024 * 1024
        )
        let expectedItems = FeedParser.items(from: fullBody, source: source)
        XCTAssertEqual(expectedItems.count, FeedParser.itemLimit)

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 16 * 1024
        ChunkedWireProtocol.chunkDelayMs = 1
        ChunkedWireProtocol.handler = { request in
            if request.url == ModelFeed.url {
                return (200, [:], Data(#"{"data":[]}"#.utf8))
            }
            return (200, ["ETag": "\"codex-v42\"", "Last-Modified": "Fri, 20 Nov 2026 12:00:00 GMT"], fullBody)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))

        let now = utc(2026, 11, 21, 12)
        let result = await NewsFetcher.refresh(NewsCache(), sources: [source], following: [], now: now)

        let delivered = ChunkedWireProtocol.bytesDelivered(for: source.url)
        let items = result.cache.items[source.id] ?? []
        XCTAssertEqual(items.count, FeedParser.itemLimit)
        XCTAssertEqual(items.map(\.id), expectedItems.map(\.id), "Early-stopped items must match full parse identically")
        XCTAssertEqual(items.map(\.title), expectedItems.map(\.title))
        XCTAssertEqual(items.map(\.link), expectedItems.map(\.link))
        XCTAssertEqual(result.cache.validators[source.url.absoluteString]?.etag, "\"codex-v42\"", "ETag must be captured on early stop")
        XCTAssertEqual(result.cache.validators[source.url.absoluteString]?.lastModified, "Fri, 20 Nov 2026 12:00:00 GMT")
        XCTAssertNil(result.cache.sourceChecks?[source.id]?.truncatedAt, "Intentional early stop must NOT mark truncatedAt")
        XCTAssertEqual(result.cache.sourceChecks?[source.id]?.succeededAt, now)
        XCTAssertNil(result.cache.unreadable)
        XCTAssertLessThan(delivered, fullBody.count / 2, "Expected early stop well before full body: delivered \(delivered) of \(fullBody.count) bytes")
    }

    func testStreamingEarlyStopOnAtomFeedRespectsPrereleasesAndTitlePrefixes() async {
        let fullBody = syntheticAtomReleases(entryCount: 150, paddingBytes: 12_000)
        XCTAssertGreaterThan(fullBody.count, 1_500_000)

        let source = FeedSource(
            id: "opencode",
            name: "OpenCode",
            url: URL(string: "https://github.com/anomalyco/opencode/releases.atom")!,
            provider: .opencodeGo,
            skipsPrereleases: true,
            skipsTitlePrefixes: ["github-v", "PR #"]
        )
        let expectedItems = FeedParser.items(from: fullBody, source: source)
        XCTAssertEqual(expectedItems.count, FeedParser.itemLimit)

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 16 * 1024
        ChunkedWireProtocol.chunkDelayMs = 2
        ChunkedWireProtocol.handler = { request in
            if request.url == ModelFeed.url {
                return (200, [:], Data(#"{"data":[]}"#.utf8))
            }
            return (200, ["ETag": "\"atom-v9\""], fullBody)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))

        let now = utc(2026, 11, 21, 12)
        let result = await NewsFetcher.refresh(NewsCache(), sources: [source], following: [], now: now)

        let delivered = ChunkedWireProtocol.bytesDelivered(for: source.url)
        let items = result.cache.items[source.id] ?? []
        XCTAssertEqual(items.map(\.id), expectedItems.map(\.id))
        XCTAssertEqual(items.map(\.title), expectedItems.map(\.title))
        XCTAssertEqual(result.cache.validators[source.url.absoluteString]?.etag, "\"atom-v9\"")
        XCTAssertNil(result.cache.sourceChecks?[source.id]?.truncatedAt)
        XCTAssertLessThan(delivered, fullBody.count * 3 / 4, "Atom feed should stop early after 30 valid entries: delivered \(delivered) of \(fullBody.count)")
    }

    func testAscendingOrderFeedSafelyFallsBackToFullRead() async {
        let fullBody = syntheticCodexRSS(itemCount: 80, paddingBytes: 4_000, ascending: true)
        let source = FeedSource(
            id: "ascending-feed",
            name: "Ascending",
            url: URL(string: "https://example.com/ascending.xml")!,
            linkContains: "#codex-"
        )

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 16 * 1024
        ChunkedWireProtocol.chunkDelayMs = 1
        ChunkedWireProtocol.handler = { _ in
            (200, ["ETag": "\"asc-v1\""], fullBody)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))

        let now = utc(2026, 11, 21, 12)
        let result = await NewsFetcher.refresh(NewsCache(), sources: [source], following: [], now: now)

        let delivered = ChunkedWireProtocol.bytesDelivered(for: source.url)
        XCTAssertEqual(delivered, fullBody.count, "Ascending-order feed must fall back to full read")
        XCTAssertEqual(result.cache.items[source.id]?.count, FeedParser.itemLimit)
        XCTAssertEqual(result.cache.validators[source.url.absoluteString]?.etag, "\"asc-v1\"")
        XCTAssertNil(result.cache.sourceChecks?[source.id]?.truncatedAt)
    }

    @MainActor
    func testSkillsStorePersistsValidatorsAndHandles304NotModified() async throws {
        let directory = try makeFolder()
        let t0 = utc(2026, 11, 20, 12)
        let t1 = t0.addingTimeInterval(20 * 60)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        let session = URLSession(configuration: configuration)

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 64 * 1024
        ChunkedWireProtocol.chunkDelayMs = 0
        ChunkedWireProtocol.handler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(request.url?.absoluteString.contains("nonSuspiciousOnly=true") == true)
            XCTAssertTrue(request.url?.absoluteString.contains("limit=30") == true)
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"skills-v1\"",
               request.value(forHTTPHeaderField: "If-Modified-Since") == "Fri, 20 Nov 2026 12:00:00 GMT" {
                return (304, ["ETag": "\"skills-v1\""], Data())
            }
            return (200, ["ETag": "\"skills-v1\"", "Last-Modified": "Fri, 20 Nov 2026 12:00:00 GMT"], SkillFeedTests.body)
        }

        let first = SkillsStore(
            directory: directory,
            fetch: { request in await SkillsStore.download(request, session: session) },
            clock: { t0 }
        )
        await first.refresh(sort: .downloads)
        XCTAssertEqual(first.listings.map(\.id), ["alice/search", "bob/search"])
        XCTAssertEqual(first.checkedAt, t0)
        XCTAssertNil(first.problem)

        // Verify persisted validators survive relaunch
        let loaded = SkillsStore.load(from: directory)
        XCTAssertEqual(loaded[.downloads]?.etag, "\"skills-v1\"")
        XCTAssertEqual(loaded[.downloads]?.lastModified, "Fri, 20 Nov 2026 12:00:00 GMT")

        let relaunched = SkillsStore(
            directory: directory,
            fetch: { request in await SkillsStore.download(request, session: session) },
            clock: { t1 }
        )
        await relaunched.refresh(sort: .downloads)
        XCTAssertEqual(relaunched.listings.map(\.id), ["alice/search", "bob/search"], "304 retains cached listings")
        XCTAssertEqual(relaunched.checkedAt, t1, "304 advances checkedAt")
        XCTAssertNil(relaunched.problem, "304 is not a failure")
        XCTAssertEqual(ChunkedWireProtocol.requests.count, 2)
        XCTAssertEqual(ChunkedWireProtocol.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"skills-v1\"")
        XCTAssertEqual(ChunkedWireProtocol.requests.last?.value(forHTTPHeaderField: "If-Modified-Since"), "Fri, 20 Nov 2026 12:00:00 GMT")

        // Verify backward-compatible decoding of legacy skills.json without etag/lastModified
        let legacyJSON = Data("""
        {"downloads":{"items":[{"owner":"alice","slug":"search","name":"Search","requirements":[]}],"checkedAt":1795000000}}
        """.utf8)
        let legacyDir = try makeFolder()
        try legacyJSON.write(to: legacyDir.appendingPathComponent(SkillsStore.cacheFileName))
        let legacyLoaded = SkillsStore.load(from: legacyDir)
        XCTAssertEqual(legacyLoaded[.downloads]?.items.map(\.id), ["alice/search"])
        XCTAssertNil(legacyLoaded[.downloads]?.etag)
        XCTAssertNil(legacyLoaded[.downloads]?.lastModified)
    }

    func testCacheControlAndExpiresSkipRefetchUntilExpiryWhileManualRefreshBypasses() async throws {
        let now = utc(2026, 11, 20, 12)
        let rss = Data("<rss version=\"2.0\"><channel><item><title>Post</title><link>https://example.com/post</link><pubDate>Fri, 20 Nov 2026 11:00:00 GMT</pubDate></item></channel></rss>".utf8)
        let source = FeedSource(id: "cached-feed", name: "Cached", url: URL(string: "https://example.com/cached.xml")!)

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 64 * 1024
        ChunkedWireProtocol.chunkDelayMs = 0
        ChunkedWireProtocol.handler = { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"cc-v1\"" {
                return (304, ["Cache-Control": "public, max-age=3600"], Data())
            }
            return (200, ["ETag": "\"cc-v1\"", "Cache-Control": "public, max-age=7200"], rss)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))

        let feedRequests = { ChunkedWireProtocol.requests.filter { $0.url == source.url }.count }

        let first = await NewsFetcher.refresh(NewsCache(), sources: [source], following: [], now: now).cache
        XCTAssertEqual(feedRequests(), 1)
        XCTAssertEqual(first.validators[source.url.absoluteString]?.freshUntil, now.addingTimeInterval(7200))

        // 30 minutes later: past 15-minute official cadence, but still within Cache-Control max-age=7200 -> skipped!
        _ = await NewsFetcher.refresh(first, sources: [source], following: [], now: now.addingTimeInterval(30 * 60))
        XCTAssertEqual(feedRequests(), 1, "Fresh Cache-Control skips outbound HTTP request")

        // On-screen cadence (5m) also skips while freshUntil holds!
        _ = await NewsFetcher.refresh(first, sources: [source], following: [], maxAge: NewsFetcher.liveInterval, now: now.addingTimeInterval(60 * 60))
        XCTAssertEqual(feedRequests(), 1)

        // Manual refresh (maxAge: 0) bypasses freshUntil and receives 304 with new max-age=3600
        let manual = await NewsFetcher.refresh(first, sources: [source], following: [], maxAge: 0, now: now.addingTimeInterval(60 * 60)).cache
        XCTAssertEqual(feedRequests(), 2, "Manual refresh bypasses freshUntil")
        XCTAssertEqual(manual.validators[source.url.absoluteString]?.freshUntil, now.addingTimeInterval(120 * 60))

        // After freshUntil expires, automatic refresh goes out
        _ = await NewsFetcher.refresh(manual, sources: [source], following: [], now: now.addingTimeInterval(120 * 60))
        XCTAssertEqual(feedRequests(), 3)

        // Header parsing edge cases
        XCTAssertEqual(NewsFetcher.freshUntil(cacheControl: "max-age=86400", expires: nil, now: now), now.addingTimeInterval(NewsFetcher.longestFreshness), "Clamped to 6-hour ceiling")
        XCTAssertEqual(NewsFetcher.freshUntil(cacheControl: "public, max-age=3600", expires: nil, age: "600", now: now), now.addingTimeInterval(3000), "Subtracts Age header")
        XCTAssertNil(NewsFetcher.freshUntil(cacheControl: "max-age=1200", expires: nil, age: nil, responseDate: "Fri, 20 Nov 2026 11:30:00 GMT", now: now), "Already expired by Date header per RFC 9111")
        XCTAssertEqual(NewsFetcher.freshUntil(cacheControl: "max-age=3600", expires: nil, age: nil, responseDate: "Fri, 20 Nov 2026 11:45:00 GMT", now: now), now.addingTimeInterval(45 * 60), "Subtracts apparent age from Date header")
        XCTAssertNil(NewsFetcher.freshUntil(cacheControl: "no-cache, max-age=3600", expires: nil, now: now))
        XCTAssertNil(NewsFetcher.freshUntil(cacheControl: "no-store, max-age=3600", expires: nil, now: now))
        XCTAssertNil(NewsFetcher.freshUntil(cacheControl: "max-age=0", expires: "Fri, 20 Nov 2026 18:00:00 GMT", now: now))
        XCTAssertEqual(NewsFetcher.freshUntil(cacheControl: nil, expires: "Fri, 20 Nov 2026 14:00:00 GMT", now: now), now.addingTimeInterval(2 * 3600))
        XCTAssertNil(NewsFetcher.freshUntil(cacheControl: nil, expires: "0", now: now))

        // Backward-compatible decoding of NewsCache.Validator without freshUntil
        let legacyValidator = try RelayEnvelope.decoder.decode(NewsCache.Validator.self, from: Data(#"{"etag":"\"v1\""}"#.utf8))
        XCTAssertEqual(legacyValidator.etag, "\"v1\"")
        XCTAssertNil(legacyValidator.freshUntil)
    }

    func testPermanentFailureBacksOff24HoursWhileForcedRetryIsImmediate() async {
        let now = utc(2026, 11, 20, 12)
        let gone = FeedSource(id: "gone-feed", name: "Gone", url: URL(string: "https://example.com/gone.xml")!)

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 64 * 1024
        ChunkedWireProtocol.chunkDelayMs = 0
        ChunkedWireProtocol.handler = { _ in (404, [:], Data()) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))

        let goneRequests = { ChunkedWireProtocol.requests.filter { $0.url == gone.url }.count }

        let first = await NewsFetcher.refresh(NewsCache(), sources: [gone], following: [], now: now).cache
        XCTAssertEqual(goneRequests(), 1)
        XCTAssertEqual(first.sourceChecks?[gone.id]?.isPermanent, true)
        XCTAssertEqual(NewsCadence.dueDate(succeededAt: nil, failedAt: now, failures: 1, retryAt: nil, isPermanent: true, interval: 900, now: now), now.addingTimeInterval(24 * 3600))

        // Still backed off at 1 hour and 23 hours
        _ = await NewsFetcher.refresh(first, sources: [gone], following: [], now: now.addingTimeInterval(3600))
        _ = await NewsFetcher.refresh(first, sources: [gone], following: [], now: now.addingTimeInterval(23 * 3600))
        XCTAssertEqual(goneRequests(), 1, "Permanent 404 backs off 24 hours")

        // Explicit user retry (forcedSources) goes out immediately
        _ = await NewsFetcher.refresh(first, sources: [gone], following: [], now: now.addingTimeInterval(60), forcedSources: [gone.id])
        XCTAssertEqual(goneRequests(), 2, "Explicit retry bypasses 24h permanent backoff")

        // Automatic retry goes out at 24 hours
        _ = await NewsFetcher.refresh(first, sources: [gone], following: [], now: now.addingTimeInterval(24 * 3600))
        XCTAssertEqual(goneRequests(), 3)
    }

    func testInPassURLDeduplicationBoundedConcurrencyEmptyVendorModelSkipAndHTTPSGuard() async {
        let now = utc(2026, 11, 20, 12)
        let sharedURL = URL(string: "https://example.com/shared.xml")!
        let rss = Data("""
        <rss version="2.0"><channel>
          <item><title>Alpha</title><link>https://example.com/a#alpha</link><pubDate>Fri, 20 Nov 2026 11:00:00 GMT</pubDate></item>
          <item><title>Beta</title><link>https://example.com/b#beta</link><pubDate>Fri, 20 Nov 2026 10:00:00 GMT</pubDate></item>
        </channel></rss>
        """.utf8)
        let sourceA = FeedSource(id: "shared-a", name: "Shared A", url: sharedURL, linkContains: "#alpha")
        let sourceB = FeedSource(id: "shared-b", name: "Shared B", url: sharedURL, linkContains: "#beta")

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 64 * 1024
        ChunkedWireProtocol.chunkDelayMs = 0
        ChunkedWireProtocol.handler = { _ in (200, ["ETag": "\"shared-v1\""], rss) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))

        // Background pass deduplicates sharedURL to 1 GET (plus ModelFeed)
        let deduped = await NewsFetcher.refresh(NewsCache(), sources: [sourceA, sourceB], following: [], now: now).cache
        XCTAssertEqual(ChunkedWireProtocol.requests.filter { $0.url == sharedURL }.count, 1, "Shared URL fetched once")
        XCTAssertEqual(deduped.items[sourceA.id]?.map(\.title), ["Alpha"])
        XCTAssertEqual(deduped.items[sourceB.id]?.map(\.title), ["Beta"])

        // Shared URL where sourceA is cached and sourceB is uncached must NOT send ETag so sourceB gets populated
        var partialCache = deduped
        partialCache.items.removeValue(forKey: sourceB.id)
        partialCache.sourceChecks?.removeValue(forKey: sourceB.id)
        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.handler = { request in
            if request.url == sharedURL {
                XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"), "Must omit validator when a grouped source has no cached items")
                return (200, ["ETag": "\"shared-v1\""], rss)
            }
            return (200, [:], Data(#"{"data":[]}"#.utf8))
        }
        let populated = await NewsFetcher.refresh(partialCache, sources: [sourceA, sourceB], following: [], maxAge: 0, now: now.addingTimeInterval(60)).cache
        XCTAssertEqual(populated.items[sourceB.id]?.map(\.title), ["Beta"])

        // Shared URL with different sizeLimits evaluates each source against its own limit
        let smallLimitSource = FeedSource(id: "shared-small", name: "Small", url: sharedURL, linkContains: "#alpha", sizeLimit: 240)
        let largeLimitSource = FeedSource(id: "shared-large", name: "Large", url: sharedURL, linkContains: "#beta", sizeLimit: 2048)
        let sized = await NewsFetcher.refresh(NewsCache(), sources: [smallLimitSource, largeLimitSource], following: [], now: now).cache
        XCTAssertNotNil(sized.sourceChecks?[smallLimitSource.id]?.truncatedAt, "Smaller source limit marks truncatedAt when group response exceeded its limit")
        XCTAssertNil(sized.sourceChecks?[largeLimitSource.id]?.truncatedAt, "Larger source limit stays complete")
        XCTAssertEqual(sized.items[smallLimitSource.id]?.map(\.title), ["Alpha"])
        XCTAssertEqual(sized.items[largeLimitSource.id]?.map(\.title), ["Beta"])

        // Pre-dispatch HTTPS guard rejects http:// without hitting URLProtocol
        let requestCountBeforeInsecure = ChunkedWireProtocol.requests.count
        let insecureFeed = await NewsFetcher.get(URL(string: "http://example.com/insecure.xml")!, validator: nil)
        guard case .unreachable = insecureFeed else { return XCTFail("Insecure feed URL must be rejected") }
        let insecureSkills = await SkillsStore.download(URLRequest(url: URL(string: "http://clawhub.ai/api/v1/skills")!), session: URLSession(configuration: configuration))
        guard case .unreachable = insecureSkills else { return XCTFail("Insecure skills URL must be rejected") }
        XCTAssertEqual(ChunkedWireProtocol.requests.count, requestCountBeforeInsecure, "Insecure URLs must never dispatch")

        // Bounded concurrency: 15 distinct feeds never exceed NewsFetcher.maxConcurrentDownloads
        ConcurrencyProbeProtocol.reset()
        let probeConfig = URLSessionConfiguration.ephemeral
        probeConfig.protocolClasses = [ConcurrencyProbeProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: probeConfig))

        let manySources = (0..<15).map {
            FeedSource(id: "s\($0)", name: "S\($0)", url: URL(string: "https://s\($0).example.com/rss.xml")!)
        }
        let concurrentResult = await NewsFetcher.refresh(NewsCache(), sources: manySources, following: [], now: now).cache
        XCTAssertEqual(concurrentResult.items.count, 15)
        XCTAssertLessThanOrEqual(ConcurrencyProbeProtocol.peakConcurrent, NewsFetcher.maxConcurrentDownloads,
                                 "Peak concurrent downloads \(ConcurrencyProbeProtocol.peakConcurrent) exceeded cap \(NewsFetcher.maxConcurrentDownloads)")
    }

    @MainActor
    func testQuantitativeWireByteReductionExceeds50Percent() async throws {
        let now = utc(2026, 11, 20, 12)
        let codexBody = syntheticCodexRSS(itemCount: 200, paddingBytes: 12_000)
        let atomBody = syntheticAtomReleases(entryCount: 150, paddingBytes: 9_000)
        let sharedBody = syntheticCodexRSS(itemCount: 60, paddingBytes: 2_000)
        let skillsBody = SkillFeedTests.body
        let modelsBody = Data(#"{"data":[{"id":"anthropic/claude-test","name":"Anthropic: Test","created":1795000000,"description":"\#(String(repeating: "m", count: 400_000))"}]}"#.utf8)

        let codex = FeedSource(id: "codex-changelog", name: "ChatGPT & Codex", url: URL(string: "https://learn.chatgpt.com/docs/changelog/rss.xml")!, linkContains: "#codex-", sizeLimit: 8 * 1024 * 1024)
        let opencode = FeedSource(id: "opencode", name: "OpenCode", url: URL(string: "https://github.com/anomalyco/opencode/releases.atom")!, skipsPrereleases: true, skipsTitlePrefixes: ["github-v"])
        let shared1 = FeedSource(id: "shared-1", name: "Shared 1", url: URL(string: "https://example.com/shared-feed.xml")!, linkContains: "#codex-")
        let shared2 = FeedSource(id: "shared-2", name: "Shared 2", url: URL(string: "https://example.com/shared-feed.xml")!, linkContains: "#chatgpt-")
        let allSources = [codex, opencode, shared1, shared2]

        // Baseline (before optimization): full downloads of every source without early-stop, without dedup,
        // without Cache-Control skip on pass 2, without Skills 304, and with background ModelFeed even when no vendors followed
        let baselinePass1 = codexBody.count + atomBody.count + sharedBody.count * 2 + modelsBody.count + skillsBody.count
        let baselinePass2 = codexBody.count + atomBody.count + sharedBody.count * 2 + modelsBody.count + skillsBody.count
        let baselineTotal = baselinePass1 + baselinePass2

        ChunkedWireProtocol.reset()
        ChunkedWireProtocol.chunkSize = 16 * 1024
        ChunkedWireProtocol.chunkDelayMs = 2
        ChunkedWireProtocol.handler = { request in
            guard let url = request.url else { return (404, [:], Data()) }
            if url == codex.url {
                return (200, ["ETag": "\"c1\"", "Cache-Control": "public, max-age=3600"], codexBody)
            }
            if url == opencode.url {
                return (200, ["ETag": "\"a1\"", "Cache-Control": "public, max-age=3600"], atomBody)
            }
            if url == shared1.url {
                return (200, ["ETag": "\"s1\"", "Cache-Control": "public, max-age=3600"], sharedBody)
            }
            if url == ModelFeed.url {
                return (200, ["ETag": "\"m1\"", "Cache-Control": "public, max-age=3600"], modelsBody)
            }
            if url.host == "clawhub.ai" {
                if request.value(forHTTPHeaderField: "If-None-Match") == "\"k1\"" {
                    return (304, ["ETag": "\"k1\""], Data())
                }
                return (200, ["ETag": "\"k1\""], skillsBody)
            }
            return (404, [:], Data())
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedWireProtocol.self]
        let session = URLSession(configuration: configuration)
        TokenroomHTTP.overrideSession(session)

        // Optimized Pass 1 (initial fetch: early-stop + dedup + empty-vendor ModelFeed skip)
        let pass1 = await NewsFetcher.refresh(NewsCache(), sources: allSources, following: [], now: now).cache
        let skills = SkillsStore(directory: try makeFolder(), fetch: { await SkillsStore.download($0, session: session) }, clock: { now })
        await skills.refresh(sort: .downloads)

        // Optimized Pass 2 (20 minutes later: Cache-Control skips feeds, Skills gets 304)
        ChunkedWireProtocol.advancePhase()
        let later = now.addingTimeInterval(20 * 60)
        _ = await NewsFetcher.refresh(pass1, sources: allSources, following: [], now: later)
        let skillsLater = SkillsStore(directory: nil, fetch: { await SkillsStore.download($0, session: session) }, clock: { later })
        // Re-check with persisted validator from skills' directory would get 304; test direct 304 via forced refresh on same store
        await skills.refresh(sort: .downloads, force: true)
        _ = skillsLater
        let optimizedPass1 = ChunkedWireProtocol.bytesDelivered(inPhase: 0)
        let optimizedPass2 = ChunkedWireProtocol.bytesDelivered(inPhase: 1)
        let optimizedTotal = optimizedPass1 + optimizedPass2

        let reductionPercent = (1.0 - Double(optimizedTotal) / Double(baselineTotal)) * 100.0
        print("WIRE_BENCHMARK baseline_total=\(baselineTotal) (pass1=\(baselinePass1), pass2=\(baselinePass2)) optimized_total=\(optimizedTotal) (pass1=\(optimizedPass1), pass2=\(optimizedPass2)) codex=\(ChunkedWireProtocol.bytesDelivered(for: codex.url))/\(codexBody.count) atom=\(ChunkedWireProtocol.bytesDelivered(for: opencode.url))/\(atomBody.count) shared=\(ChunkedWireProtocol.bytesDelivered(for: shared1.url))/\(sharedBody.count * 2) reduction_pct=\(String(format: "%.1f", reductionPercent))%")

        XCTAssertLessThan(optimizedPass1, baselinePass1 / 2, "Pass 1 alone should cut >50% via streaming early-stop + dedup + model skip")
        XCTAssertEqual(optimizedPass2, 0, "Pass 2 should transfer 0 body bytes via Cache-Control + Skills 304")
        XCTAssertGreaterThan(reductionPercent, 50.0, "Overall wire byte reduction must exceed 50%")
    }
}

private final class ChunkedWireProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    private nonisolated(unsafe) static var _requests: [URLRequest] = []
    private nonisolated(unsafe) static var _bytesByURL: [URL: Int] = [:]
    private nonisolated(unsafe) static var _bytesByPhase: [Int: Int] = [:]
    private nonisolated(unsafe) static var _phase = 0
    private nonisolated(unsafe) static var _totalBytes = 0
    nonisolated(unsafe) static var chunkSize = 16 * 1024
    nonisolated(unsafe) static var chunkDelayMs = 1

    static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    static var requests: [URLRequest] {
        lock.withLock { _requests }
    }

    static var totalBytesDelivered: Int {
        lock.withLock { _totalBytes }
    }

    static func bytesDelivered(for url: URL) -> Int {
        lock.withLock { _bytesByURL[url] ?? 0 }
    }

    static func bytesDelivered(inPhase phase: Int) -> Int {
        lock.withLock { _bytesByPhase[phase] ?? 0 }
    }

    static func advancePhase() {
        lock.withLock { _phase += 1 }
    }

    static func reset() {
        lock.withLock {
            _handler = nil
            _requests = []
            _bytesByURL = [:]
            _bytesByPhase = [:]
            _phase = 0
            _totalBytes = 0
        }
    }

    private let stopLock = NSLock()
    private nonisolated(unsafe) var stopped = false

    private var isStopped: Bool {
        stopLock.withLock { stopped }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let (status, headers, body, requestPhase) = Self.lock.withLock { () -> (Int, [String: String], Data, Int) in
            Self._requests.append(request)
            let result = Self._handler?(request) ?? (404, [:], Data())
            return (result.0, result.1, result.2, Self._phase)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if body.isEmpty {
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let step = max(1, Self.chunkSize)
        let delay = Self.chunkDelayMs
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var offset = 0
            while offset < body.count {
                if self.isStopped { return }
                let end = min(offset + step, body.count)
                let slice = body.subdata(in: offset..<end)
                Self.lock.withLock {
                    Self._bytesByURL[url, default: 0] += slice.count
                    Self._bytesByPhase[requestPhase, default: 0] += slice.count
                    Self._totalBytes += slice.count
                }
                self.client?.urlProtocol(self, didLoad: slice)
                offset = end
                if offset < body.count, delay > 0 {
                    Thread.sleep(forTimeInterval: Double(delay) / 1000.0)
                }
            }
            if !self.isStopped {
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        stopLock.withLock { stopped = true }
    }
}

private final class ConcurrencyProbeProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var active = 0
    private nonisolated(unsafe) static var peak = 0

    static var peakConcurrent: Int {
        lock.withLock { peak }
    }

    static func reset() {
        lock.withLock {
            active = 0
            peak = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.lock.withLock {
            Self.active += 1
            if Self.active > Self.peak { Self.peak = Self.active }
        }
        let body = Data("<rss version=\"2.0\"><channel><item><title>\(url.host ?? "x")</title><link>https://example.com/\(url.host ?? "x")</link></item></channel></rss>".utf8)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: body)
            self.client?.urlProtocolDidFinishLoading(self)
            Self.lock.withLock { Self.active = max(0, Self.active - 1) }
        }
    }

    override func stopLoading() {}
}
