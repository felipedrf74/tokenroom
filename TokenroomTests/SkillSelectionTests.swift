import XCTest
@testable import Tokenroom

final class SkillSelectionTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_798_000_000)

    private static func skill(_ id: String, name: String? = nil, _ summary: String = "Reviews source code in a repository and lists the bugs it finds",
                              installs: Int? = 600, stars: Int? = 40, age: Double = 30, categories: [String]? = ["development"], topics: [String]? = nil) -> SkillListing {
        let parts = id.split(separator: "/").map(String.init)
        return SkillListing(owner: parts[0], slug: parts[1], name: name ?? parts[1], summary: summary, version: nil, updatedAt: now.addingTimeInterval(-age * 86_400),
                            downloads: 9_000, stars: stars, requirements: [], sourceRank: 1, installs: installs, categories: categories, topics: topics)
    }

    private static func curate(_ listings: [SkillListing], connected: Set<Provider> = []) -> SkillSelection {
        SkillSelection.curate([.downloads: listings], connected: connected, now: now)
    }

    private static let subjects = ["lint", "docker", "compiler", "schema", "kernel", "parser", "router", "bundle", "coverage", "profile", "packet", "socket"]
    private static func shelf(_ count: Int = 12) -> [SkillListing] {
        subjects.prefix(count).enumerated().map { index, subject in
            skill("maker-\(index)/\(subject)", "Handles \(subject) work number\(index) kind\(index) part\(index) for code step\(index) goal\(index) plan\(index)")
        }
    }

    func testTheFieldsClawHubSendsAreRead() throws {
        let catalog = Data("""
        {"items":[{"ownerHandle":"ada-tools","slug":"file-drop","displayName":"File drop","summary":"Moves files","categories":["development",7],"topics":["files"],
          "createdAt":1790000000000,"updatedAt":1791000000000,"latestVersion":{"version":"2.1"},"stats":{"downloads":900,"installs":80,"stars":12,"versions":6}}]}
        """.utf8)
        let listed = try XCTUnwrap(SkillFeed.parse(catalog).listings.first)
        XCTAssertEqual([listed.installs, listed.versionCount, listed.downloads, listed.stars], [80, 6, 900, 12])
        XCTAssertEqual(listed.createdAt, Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertEqual(listed.categories, ["development"], "A value that isn't text is left out")
        XCTAssertEqual(listed.topics, ["files"])
        XCTAssertNil(listed.isOfficial)

        let trending = Data("""
        {"items":[{"rank":1,"slug":"file-drop","displayName":"File drop","source":"clawhub","official":false,"publisher":{"handle":"ada-tools","official":true},"categories":["security"],
          "metrics":{"lifetimeInstalls":80,"trending24hDownloads":40,"trending24hInstalls":3,"updatedAt":1794000000000},
          "trust":{"clawHubVerdict":"clean","installability":"blocked"}}]}
        """.utf8)
        let hot = try XCTUnwrap(SkillFeed.parse(trending).listings.first)
        XCTAssertEqual([hot.recentDownloads, hot.recentInstalls, hot.installs], [40, 3, 80])
        XCTAssertEqual(hot.isOfficial, true, "Said of the publisher")
        XCTAssertEqual(hot.isInstallable, false)
        XCTAssertNil(hot.updatedAt, "Trending dates its metrics, not the skill")
    }

    func testOnlyTheDevelopmentListAsksForMoreThanTheShelf() {
        func query(_ sort: SkillSort) -> [String: String] {
            let items = URLComponents(url: SkillFeed.request(sort: sort).url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }
        XCTAssertEqual(query(.development), ["sort": "downloads", "limit": "100", "nonSuspiciousOnly": "true", "category": "development"])
        for sort in SkillSort.rankings {
            XCTAssertEqual(query(sort)["limit"], "30")
            XCTAssertNil(query(sort)["category"])
        }
        XCTAssertEqual(SkillShelf.all, [.curated, .ranking(.trending), .ranking(.downloads), .ranking(.newest)], "The curated list first, the three rankings beside it")
    }

    func testCopiesOfOneListingAreMergedWithoutLosingFields() {
        var catalog = Self.skill("ada-tools/file-drop")
        catalog.isInstallable = nil
        var hot = Self.skill("ada-tools/file-drop", installs: 1, stars: nil)
        hot.recentInstalls = 3; hot.isInstallable = true
        let merged = SkillSelection.merge([[catalog], [hot]])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.installs, 600)
        XCTAssertEqual(merged.first?.stars, 40)
        XCTAssertEqual(merged.first?.recentInstalls, 3)
        XCTAssertEqual(merged.first?.isInstallable, true)
    }

    func testUnsafeAndAbandonedSkillsNeverAppearEvenWhenTheListIsShort() {
        var blocked = Self.skill("a/blocked"); blocked.isInstallable = false
        let listings = [Self.skill("b/kept"), blocked,
                        Self.skill("c/old-one", "Deprecated: this one is no longer maintained, use another"),
                        Self.skill("d/coin", "Buys the next memecoin for you from the terminal"),
                        Self.skill("e/chain", "Hires on-chain workers and pays them for code")]
        let selection = Self.curate(listings)
        XCTAssertEqual(selection.skills.map(\.id), ["b/kept"])
        XCTAssertEqual(selection.relaxed, SkillSelection.Gate.allCases)
    }

    func testGatesRelaxInTheStatedOrderAndSaySo() {
        let stale = Self.skill("late/archive", "Reads zip and tar archives from the command line", age: 700)
        let unused = Self.skill("new/beacon", "Watches a build and reports the first failing step", installs: 2, stars: 0)
        let vague = Self.skill("odd/thing", "Does things", age: 1)
        XCTAssertEqual(SkillSelection.Gate.allCases, [.recent, .used, .described])

        let full = Self.curate(Self.shelf() + [stale, unused, vague])
        XCTAssertEqual(full.relaxed, [])
        XCTAssertTrue(Set(full.skills.map(\.id)).isDisjoint(with: [stale.id, unused.id, vague.id]))

        let nine = Self.curate(Self.shelf(9) + [stale, unused, vague])
        XCTAssertEqual(nine.relaxed, [.recent])
        XCTAssertEqual(nine.skills.first { $0.id == stale.id }?.reasons.first?.text, "Not updated in over 18 months")
        XCTAssertFalse(nine.skills.contains { $0.id == unused.id })

        let eight = Self.curate(Self.shelf(8) + [stale, unused, vague])
        XCTAssertEqual(eight.relaxed, [.recent, .used])
        XCTAssertEqual(eight.skills.first { $0.id == unused.id }?.why, "Little use so far · Coding")
        XCTAssertFalse(eight.skills.contains { $0.id == vague.id })

        XCTAssertEqual(Self.curate([]), SkillSelection(skills: [], relaxed: SkillSelection.Gate.allCases))
    }

    func testAgreeingSignalsBeatOneInflatedNumber() {
        XCTAssertGreaterThan(SkillSelection.use(Self.skill("a/x", installs: 600, stars: 40)), SkillSelection.use(Self.skill("a/x", installs: 90_000, stars: 1)))
        XCTAssertGreaterThan(SkillSelection.use(Self.skill("a/x", installs: 600, stars: 40)), SkillSelection.use(Self.skill("a/x", installs: 30, stars: 900)))
        XCTAssertGreaterThan(SkillSelection.use(Self.skill("a/x", installs: 600, stars: 40)), SkillSelection.use(Self.skill("a/x", installs: 600, stars: nil)), "Half the evidence counts for less")
        XCTAssertEqual(SkillSelection.use(Self.skill("a/x", installs: nil, stars: nil)), 0)
        var pushed = Self.skill("a/pushed", installs: 1, stars: nil); pushed.recentDownloads = 50_000
        XCTAssertFalse(Self.curate(Self.shelf() + [pushed]).skills.contains { $0.id == pushed.id }, "24-hour downloads alone prove nothing")
    }

    func testNearDuplicatesFoldIntoTheMoreUsedCopy() {
        let best = Self.skill("one/branch-keeper", "Cleans merged branches after a release", installs: 9_000, stars: 700)
        let renamed = Self.skill("two/branch-keeper-pro", "Tidies up what a finished release leaves behind")
        let text = "Finds slow database queries, explains their plans and proposes the smallest index that fixes each one"
        let original = Self.skill("three/query-tuner", text, installs: 2_000, stars: 90), copied = Self.skill("four/index-wizard", text + " quickly")
        let skills = Self.curate(Self.shelf() + [renamed, best, copied, original]).skills
        XCTAssertEqual(skills.first { $0.id == best.id }?.similar.map(\.id), [renamed.id])
        XCTAssertEqual(skills.first { $0.id == original.id }?.similar.map(\.id), [copied.id])
        XCTAssertFalse(skills.contains { [renamed.id, copied.id].contains($0.id) })
        XCTAssertTrue(skills.filter { $0.id.hasPrefix("maker-") }.allSatisfy(\.similar.isEmpty), "Different subjects stay apart")
    }

    func testOnePublisherCannotFillTheList() {
        let many = Self.subjects.map { subject in Self.skill("prolific/\(subject)-kit", "Covers \(subject) for \(subject)ing people", installs: 9_000, stars: 900) }
        let others = Self.shelf().map { listing in var listing = listing; listing.slug = "other" + listing.slug; listing.name = listing.slug; return listing }
        let owners = Self.curate(many + others).skills.map(\.listing.owner)
        XCTAssertEqual(owners.prefix(10).filter { $0 == "prolific" }.count, 2)
        XCTAssertEqual(owners.filter { $0 == "prolific" }.count, 3)
    }

    func testCategoriesComeFromWhatASkillSaysItDoes() {
        XCTAssertEqual(SkillCategory.of(Self.skill("a/unit-tests", categories: nil)), .coding)
        XCTAssertEqual(SkillCategory.of(Self.skill("a/pr-review", name: "PR review", "Reads a pull request the way a careful teammate would.", categories: nil)), .coding)
        XCTAssertEqual(SkillCategory.of(Self.skill("a/changelog", name: "Changelog", "Keeps a changelog honest as a branch moves.", categories: nil)), .coding)
        XCTAssertEqual(SkillCategory.of(Self.skill("a/release-notes", name: "Release notes", "Turns a branch's commits into notes people read.", categories: nil)), .coding)
        XCTAssertEqual(SkillCategory.of(Self.skill("a/leaf", "Checks the weather and plans travel", categories: ["lifestyle"])), .everyday)
        XCTAssertEqual(SkillCategory.of(Self.skill("a/leaf", "Reads PDF documents and spreadsheets", categories: ["other"])), .documents)
        XCTAssertEqual(SkillCategory.of(Self.skill("a/leaf", "Finds a vulnerability and leaked secrets", categories: ["security"])), .security)
        XCTAssertEqual(SkillCategory.of(Self.skill("a/leaf", "Lorem ipsum", categories: nil)), .other)
    }

    func testTheListMixesCategoriesAndCanBeFilteredByOne() {
        let apps = ["ledger", "inbox", "agenda"].enumerated().map { index, name in
            Self.skill("app-\(index)/\(name)", ["Posts invoices to Slack", "Sorts Gmail by sender", "Plans meetings around a shared calendar"][index], categories: ["integrations"])
        }
        let selection = Self.curate(Self.shelf() + apps)
        XCTAssertGreaterThanOrEqual(selection.skills.prefix(5).filter { $0.category == .apps }.count, 1, "Coding alone doesn't take the first places")
        XCTAssertEqual(selection.categories, [.coding, .apps])
        XCTAssertEqual(Set(selection.shown(in: .apps).map(\.id)), Set(apps.map(\.id)))
        XCTAssertLessThanOrEqual(selection.shown().count, SkillSelection.limit)
    }

    func testAConnectedToolRaisesItsSkillsAndIsNamedAsTheReason() throws {
        let named = Self.skill("zed/cursor-rules", "Writes project rules for the editor", topics: ["rules"])
        let mention = Self.skill("fan-two/notes-keeper", "Keeps notes. Use when Claude needs to remember a code decision")
        let listings = Self.shelf() + [named, mention]
        let without = Self.curate(listings), with = Self.curate(listings, connected: [.cursor, .claude])
        let before = try XCTUnwrap(without.skills.firstIndex { $0.id == named.id }), after = try XCTUnwrap(with.skills.firstIndex { $0.id == named.id })
        XCTAssertLessThan(after, before)
        XCTAssertEqual(with.skills[after].why, "Related to Cursor, which you use · Widely used")
        XCTAssertFalse(without.skills[before].why.contains("Cursor"))
        XCTAssertFalse(try XCTUnwrap(with.skills.first { $0.id == mention.id }).why.contains("Claude"), "A passing mention isn't a match")
    }

    func testTheConnectedReasonIsTrueForAliasesAndLeavesOutHiddenTopics() throws {
        let gemini = Self.skill("g/gemini-cli", "Runs prompts against a model from the terminal")
        let windsurf = Self.skill("w/windsurf-rules", "Generates editor rules for repositories")
        let hidden = Self.skill("t/repo-mapper", "Draws a map of the files in a codebase", topics: ["claude"])
        let both = Self.skill("b/cursor-notes", "Keeps architecture decisions beside the project", topics: ["claude"])
        let listings = Self.shelf() + [gemini, windsurf, hidden, both]
        let with = Self.curate(listings, connected: [.antigravity, .devin, .claude, .cursor]), without = Self.curate(listings)
        func why(_ listing: SkillListing) throws -> String { try XCTUnwrap(with.skills.first { $0.id == listing.id }).why }
        XCTAssertEqual(try why(gemini), "Related to Antigravity, which you use · Widely used")
        XCTAssertEqual(try why(windsurf), "Related to Devin, which you use · Widely used")
        XCTAssertEqual(try why(hidden), "Widely used · Coding", "The reader can't see its topics")
        XCTAssertEqual(try why(both), "Related to Cursor, which you use · Widely used", "The tool in its name, not the one in its topics")
        XCTAssertLessThan(try XCTUnwrap(with.skills.firstIndex { $0.id == hidden.id }), try XCTUnwrap(without.skills.firstIndex { $0.id == hidden.id }),
                          "A topic still helps the order")
    }

    func testAPickWithoutReasonsKeepsItsSimilarSkills() throws {
        let first = Self.skill("one/ceramic-glaze", "Logs kiln firings and stoneware glaze batches", installs: 40, stars: 10, categories: nil)
        let copy = Self.skill("two/ceramic-glaze-pro", "Keeps pottery kiln logs for stoneware batches", installs: 25, stars: 6, categories: nil)
        let row = try XCTUnwrap(Self.curate(Self.shelf() + [first, copy]).skills.first { $0.id == first.id })
        XCTAssertTrue(row.reasons.isEmpty)
        XCTAssertEqual(row.pick(on: .curated)?.similar.map(\.id), [copy.id])
        XCTAssertNil(row.pick(on: .ranking(.trending)), "Tokenroom didn't pick a ranking's rows")
    }

    func testAPublishersThirdGoodSkillComesBeforeAStaleOne() {
        func good(_ publishers: Int) -> [SkillListing] {
            Self.shelf().prefix(publishers * 3).enumerated().map { index, listing in
                var listing = listing
                listing.owner = "publisher-\(index % publishers)"
                return listing
            }
        }
        let stale = [Self.skill("old-1/archive", "Reads zip and tar archives from the command line", installs: 50, stars: 10, age: 700),
                     Self.skill("old-2/beacon", "Watches a build and reports the first failing step", installs: 50, stars: 10, age: 700)]
        let twelve = Self.curate(good(4) + stale)
        XCTAssertEqual(twelve.relaxed, [], "Twelve good skills fill the list")
        XCTAssertEqual(Set(twelve.skills.map(\.id)), Set(good(4).map(\.id)))
        let nine = Self.curate(good(3) + stale)
        XCTAssertEqual(nine.relaxed, [.recent])
        XCTAssertEqual(Set(nine.skills.suffix(2).map(\.id)), Set(stale.map(\.id)), "Stale skills only fill the end")
    }

    func testAStaleSkillNeverComesBeforeAGoodOneWhateverItsScore() {
        let good = Self.shelf(9).enumerated().map { index, listing in
            var listing = listing
            listing.owner = "publisher-\(index % 3)"
            return listing
        }
        let popular = Self.skill("legacy/archive", "Reads zip and tar archives from the command line", installs: 20_000, stars: 5_000, age: 700)
        let curated = Self.curate(good + [popular])
        XCTAssertEqual(curated.relaxed, [.recent])
        XCTAssertEqual(curated.skills.map(\.id).last, popular.id)
        XCTAssertEqual(Set(curated.skills.dropLast().map(\.id)), Set(good.map(\.id)))
    }

    func testAStaleSkillNeverHidesAGoodOneThatResemblesIt() {
        let good = Self.shelf(4)
        var stale = Self.skill("legacy/lint", "Handles lint work from years ago", installs: 20_000, stars: 5_000, age: 700)
        stale.name = "lint"
        let curated = Self.curate(good + [stale])
        XCTAssertEqual(Set(curated.skills.map(\.id)), Set(good.map(\.id)))
        XCTAssertEqual(curated.skills.first { $0.id == good[0].id }?.similar.map(\.id), [stale.id])
    }

    func testTheReasonOnlyNamesSignalsThatFired() throws {
        let some = Self.skill("a/lantern", "Formats commit messages for a code repository", installs: 150, stars: 8)
        let few = Self.skill("b/harbor", "Runs database migrations from the terminal", installs: 40, stars: 6)
        let uncategorized = Self.skill("c/mystery", "Helps with eclectic hobbies around the house", installs: 900, stars: 60, categories: nil)
        let skills = Self.curate(Self.shelf() + [some, few, uncategorized]).skills
        XCTAssertEqual(skills.first { $0.id.hasPrefix("maker-") }?.why, "Widely used · Coding")
        XCTAssertEqual(skills.first { $0.id == some.id }?.why, "In use · Coding")
        XCTAssertEqual(skills.first { $0.id == few.id }?.why, "Coding")
        XCTAssertEqual(skills.first { $0.id == uncategorized.id }?.why, "Widely used")
    }

    func testTheOrderIsTheSameWhateverOrderTheListsArriveIn() {
        let listings = Self.shelf()
        XCTAssertEqual(Self.curate(listings).skills.map(\.id), Self.curate(listings.reversed()).skills.map(\.id))
    }

    func testSkillFormattingProducesCompactCountsAndAccessibleSummary() {
        let locale = Locale(identifier: "en_US")
        let item = Self.skill("a/pr-review", name: "PR review", installs: 600, stars: 1_240)
        XCTAssertEqual(SkillFormatting.compactCount(600, locale: locale), "600")
        XCTAssertEqual(SkillFormatting.metricsSummary(for: item, similarCount: 1, locale: locale), "600 installs · 9K downloads · ★ 1.2K · +1 similar")
        XCTAssertEqual(SkillFormatting.metricsAccessibilityLabel(for: item, similarCount: 1, locale: locale),
                       "600 lifetime installs, 9,000 lifetime downloads, 1,240 stars, 1 similar skill")
    }
}

final class SkillShelfTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_798_000_000)

    private static func body(_ owner: String, _ subjects: [String]) -> Data {
        let items: [[String: Any]] = subjects.map {
            ["ownerHandle": owner + "-" + $0, "slug": $0, "displayName": $0, "summary": "Runs \($0) checks on code", "updatedAt": 1_797_000_000_000,
             "categories": ["development"], "stats": ["downloads": 9_000, "installs": 700, "stars": 50, "versions": 3]]
        }
        return try! JSONSerialization.data(withJSONObject: ["items": items])
    }
    private static func isDevelopment(_ request: URLRequest) -> Bool { request.url?.query()?.contains("category=development") == true }
    private static func answer(_ request: URLRequest) -> SkillsStore.Answer {
        .body(isDevelopment(request) ? body("dev", ["lint", "docker"]) : body("top", ["schema", "parser"]))
    }

    @MainActor func testTheCuratedListIsTheDefaultAndAsksAtMostEveryFifteenMinutes() async {
        let calls = LockedBox<[String]>([]), clock = LockedBox(Self.now)
        let store = SkillsStore(fetch: { request in
            calls.value.append(request.url?.query() ?? "")
            return Self.answer(request)
        }, clock: { clock.value })
        XCTAssertEqual(store.shelf, .curated)
        XCTAssertTrue(calls.value.isEmpty, "Nothing is read until Skills opens")
        await store.show(.curated)
        XCTAssertEqual(calls.value.count, SkillSelection.sources.count)
        XCTAssertEqual(Set(store.rows.map(\.id)), ["dev-lint/lint", "dev-docker/docker", "top-schema/schema", "top-parser/parser"])
        XCTAssertEqual(store.shelfCheckedAt, Self.now)
        clock.value = Self.now.addingTimeInterval(14 * 60)
        await store.show(.curated)
        XCTAssertEqual(calls.value.count, 2, "Fresh lists aren't asked for again")
        await store.show(.ranking(.downloads))
        XCTAssertEqual(calls.value.count, 2, "Most downloaded is the same list")
        clock.value = Self.now.addingTimeInterval(16 * 60)
        await store.show(.curated)
        XCTAssertEqual(calls.value.count, 4)
        XCTAssertFalse(store.isShelfRefreshing)
    }

    @MainActor func testRankingsKeepClawHubsOrderAndEveryEntry() async {
        let store = SkillsStore(fetch: { _ in .body(SkillFeedTests.body) }, clock: { Self.now })
        await store.show(.ranking(.newest))
        XCTAssertEqual(store.rows.map(\.id), ["alice/search", "bob/search"], "Unfiltered, as given")
        XCTAssertTrue(store.rows.allSatisfy(\.reasons.isEmpty), "Tokenroom didn't pick these")
        XCTAssertEqual(store.sort, .newest)
    }

    @MainActor func testOneFailedListLeavesTheOtherAndIsNamed() async {
        let store = SkillsStore(fetch: { Self.isDevelopment($0) ? .status(429, retryAfter: "600") : Self.answer($0) }, clock: { Self.now })
        await store.show(.curated)
        XCTAssertEqual(store.rows.count, 2)
        XCTAssertEqual(store.failedSources, [.development])
        XCTAssertEqual(store.shelfProblem, "Couldn't load ClawHub's Development list. These picks come from the rest.")
        XCTAssertEqual(store.shelfRetryAt, Self.now.addingTimeInterval(600))
        await store.show(.ranking(.downloads))
        XCTAssertNil(store.shelfProblem, "The other list is fine on its own")

        let down = SkillsStore(fetch: { _ in .status(503, retryAfter: nil) }, clock: { Self.now })
        await down.show(.curated)
        XCTAssertTrue(down.rows.isEmpty)
        XCTAssertEqual(down.shelfProblem, "ClawHub is unavailable. Try again later.")
    }

    @MainActor func testAFailedRecheckKeepsThePicksAndSaysTheyAreOlder() async {
        let fails = LockedBox(false)
        let store = SkillsStore(fetch: { fails.value && Self.isDevelopment($0) ? .status(503, retryAfter: nil) : Self.answer($0) }, clock: { Self.now })
        await store.show(.curated)
        fails.value = true
        await store.show(.curated, force: true)
        XCTAssertEqual(store.rows.count, 4)
        XCTAssertEqual(store.shelfProblem, "Couldn't check ClawHub's Development list. These picks use its last available result.")
    }

    @MainActor func testClosingSkillsCancelsBothReads() async {
        let gate = AsyncTestGate()
        let store = SkillsStore(fetch: { request in await gate.wait(); return Self.answer(request) }, clock: { Self.now })
        let reader = Task { await store.show(.curated) }
        await gate.waitUntilEntered(2)
        XCTAssertTrue(store.isShelfRefreshing)
        reader.cancel(); gate.open(); await reader.value
        XCTAssertTrue(store.rows.isEmpty)
        XCTAssertNil(store.shelfProblem)
    }

    @MainActor func testConnectingAToolReordersWithoutARequest() async {
        let calls = LockedBox(0)
        let store = SkillsStore(fetch: { request in
            calls.value += 1
            return .body(Self.isDevelopment(request) ? Self.body("dev", ["lint", "zed-cursor"]) : Self.body("top", ["schema"]))
        }, clock: { Self.now })
        await store.show(.curated)
        XCTAssertNotEqual(store.rows.first?.listing.slug, "zed-cursor")
        store.connected = [.cursor]
        XCTAssertEqual(store.rows.first?.listing.slug, "zed-cursor")
        XCTAssertEqual(calls.value, 2)
    }

    @MainActor func testAListSavedByAnEarlierVersionOpensWithoutItsMetricDate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tokenroom.tests.skills." + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = "{\"owner\":\"ada-tools\",\"slug\":\"file-drop\",\"name\":\"File drop\",\"updatedAt\":1794000000,\"requirements\":[],\"sourceRank\":1,\"installs\":120}"
        let saved = "{\"trending\":{\"items\":[\(item)],\"checkedAt\":1794000060},\"downloads\":{\"items\":[\(item)],\"checkedAt\":1794000060}}"
        try Data(saved.utf8).write(to: directory.appendingPathComponent(SkillsStore.cacheFileName))
        let loaded = SkillsStore.load(from: directory)
        XCTAssertEqual(loaded[.trending]?.items.first?.installs, 120)
        XCTAssertNil(loaded[.trending]?.items.first?.updatedAt)
        XCTAssertNotNil(loaded[.downloads]?.items.first?.updatedAt)
        XCTAssertNil(loaded[.downloads]?.items.first?.categories)
        let store = SkillsStore(directory: directory, fetch: { _ in .unreachable }, clock: { Self.now })
        XCTAssertEqual(store.rows.map(\.id), ["ada-tools/file-drop"], "Shown at once")
    }

    @MainActor func testAListSavedByAnEarlierVersionIsReadInFullOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tokenroom.tests.skills." + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checked = Int(Self.now.timeIntervalSince1970) - 300
        let item = #"{"owner":"top-schema","slug":"schema","name":"schema","summary":"Runs schema checks on code","updatedAt":1797000000,"downloads":9000,"stars":50,"requirements":[],"sourceRank":1}"#
        let saved = #"{"downloads":{"items":[\#(item)],"checkedAt":\#(checked),"etag":"\"old\"","lastModified":"Tue, 01 Dec 2026 00:00:00 GMT"}}"#
        try Data(saved.utf8).write(to: directory.appendingPathComponent(SkillsStore.cacheFileName))
        let clock = LockedBox(Self.now), isDown = LockedBox(true), asked = LockedBox<[(list: String, isConditional: Bool)]>([])
        func open() -> SkillsStore {
            SkillsStore(directory: directory, fetch: { request in
                let isConditional = request.value(forHTTPHeaderField: "If-None-Match") != nil || request.value(forHTTPHeaderField: "If-Modified-Since") != nil
                asked.value.append((Self.isDevelopment(request) ? "development" : "downloads", isConditional))
                if isDown.value { return .unreachable }
                if isConditional { return .notModified() }
                guard case .body(let data, _, _) = Self.answer(request) else { return .unreachable }
                return .body(data, etag: "\"new\"")
            }, clock: { clock.value })
        }
        func downloads() -> [Bool] { asked.value.filter { $0.list == "downloads" }.map(\.isConditional) }

        let store = open()
        XCTAssertEqual(store.rows.map(\.id), ["top-schema/schema"], "Shown at once")
        XCTAssertNil(store.rows.first?.listing.installs)
        await store.show(.curated)
        XCTAssertEqual(downloads(), [false], "Asked for at once, in full, though it was checked five minutes ago")
        XCTAssertTrue(store.rows.contains { $0.id == "top-schema/schema" }, "A failed read keeps it")
        isDown.value = false
        await store.show(.curated)
        XCTAssertEqual(downloads(), [false, false], "Still in full after the failure")
        XCTAssertEqual(store.rows.first { $0.id == "top-schema/schema" }?.listing.installs, 700)
        await store.show(.curated)
        XCTAssertEqual(downloads().count, 2, "Once")

        let next = open()
        await next.show(.curated)
        XCTAssertEqual(downloads().count, 2, "What this version saved counts as fresh")
        clock.value = Self.now.addingTimeInterval(16 * 60)
        await next.show(.curated)
        XCTAssertEqual(downloads(), [false, false, true])
    }

    @MainActor func testARetryTimeThatHasPassedIsNotShown() async {
        let clock = LockedBox(Self.now), isLimited = LockedBox(true)
        let store = SkillsStore(fetch: { request in
            guard Self.isDevelopment(request) || !isLimited.value else { return Self.answer(request) }
            return isLimited.value ? .status(429, retryAfter: "60") : .status(503, retryAfter: nil)
        }, clock: { clock.value })
        await store.show(.curated)
        XCTAssertEqual(store.shelfRetryAt, Self.now.addingTimeInterval(60))
        clock.value = Self.now.addingTimeInterval(300)
        XCTAssertNil(store.shelfRetryAt)
        isLimited.value = false
        await store.show(.curated, force: true)
        XCTAssertNil(store.shelfRetryAt, "ClawHub is down; it no longer asks for a wait")
        XCTAssertNotNil(store.shelfProblem)

        isLimited.value = true
        let ranking = SkillsStore(fetch: { _ in isLimited.value ? .status(429, retryAfter: "60") : .status(503, retryAfter: nil) }, clock: { clock.value })
        await ranking.show(.ranking(.newest))
        XCTAssertEqual(ranking.shelfRetryAt, clock.value.addingTimeInterval(60))
        clock.value = clock.value.addingTimeInterval(120)
        isLimited.value = false
        await ranking.show(.ranking(.newest), force: true)
        XCTAssertNil(ranking.shelfRetryAt)
    }

    @MainActor func testARetryTimeThatIsNowIsNotShownBesideAnotherProblem() async {
        let clock = LockedBox(Self.now), isLimited = LockedBox(true)
        let store = SkillsStore(fetch: { _ in isLimited.value ? .status(429, retryAfter: "60") : .status(503, retryAfter: nil) }, clock: { clock.value })
        await store.show(.ranking(.newest))
        clock.value = Self.now.addingTimeInterval(60)
        isLimited.value = false
        await store.show(.ranking(.newest), force: true)
        XCTAssertNil(store.shelfRetryAt)
        clock.value = Self.now
        XCTAssertNil(store.shelfRetryAt, "A clock set back doesn't bring back a wait that ended")
        XCTAssertEqual(store.shelfProblem, "ClawHub is unavailable. Try again later.")
    }

    @MainActor func testOfflineAfterAnUpdateSaysOfflineAndNotThatClawHubFailed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tokenroom.tests.skills." + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = #"{"owner":"top-schema","slug":"schema","name":"schema","summary":"Runs schema checks on code","updatedAt":1797000000,"downloads":9000,"stars":50,"requirements":[],"sourceRank":1}"#
        try Data(#"{"downloads":{"items":[\#(item)],"checkedAt":\#(Int(Self.now.timeIntervalSince1970) - 300)}}"#.utf8).write(to: directory.appendingPathComponent(SkillsStore.cacheFileName))
        let store = SkillsStore(directory: directory, fetch: { _ in .offline }, clock: { Self.now })
        await store.show(.curated)
        XCTAssertEqual(store.rows.map(\.id), ["top-schema/schema"])
        XCTAssertEqual(store.shelfProblem, "More skills will load when you're online.")
        let empty = SkillsStore(fetch: { _ in .offline }, clock: { Self.now })
        await empty.show(.curated)
        XCTAssertEqual(empty.shelfProblem, "Skills will load when you're online.")
    }

    @MainActor func testSavingAPickSaysWhereItWasFound() {
        let pick = SkillListing(owner: "owner", slug: "tool", name: "Tool", summary: nil, version: nil, updatedAt: nil, downloads: nil, stars: nil, requirements: [], sourceRank: 2)
        XCTAssertEqual(pick.bookmark(shelf: .curated, checkedAt: Self.now).skill?.ranking, "Picks")
        XCTAssertEqual(pick.bookmark(shelf: .ranking(.newest), checkedAt: Self.now).skill?.ranking, "Newest · Rank 2")
    }
}
