import XCTest
@testable import Tokenroom

final class NewsTodayStoriesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_176_000)

    private func item(_ id: String, _ title: String, source: String = "Feed", kind: NewsSourceKind?) -> FeedItem {
        FeedItem(id: id, title: title, published: now, source: source, sourceID: source.lowercased(), kind: kind)
    }

    private func earlierStories(_ items: [FeedItem], collection: NewsCollection?, query: String = "") -> [FeedItem] {
        items.filter { item in
            let kind = item.kind ?? .officialAnnouncement
            let matches: Bool
            switch collection {
            case .release: matches = kind == .officialAnnouncement
            case .voice: matches = kind == .commentary
            case .status: matches = kind == .officialStatus
            case .model, .retirement: matches = false
            case nil: matches = true
            }
            return matches && NewsSearch.matches(query, title: item.displayTitle, source: item.source)
        }
    }

    func testABlankQueryKeepsTheCollectionAndASearchStillReadsTheShownTitle() {
        let items = [
            item("a", "0.157.0", source: "Codex", kind: .officialAnnouncement),
            item("b", "Add discernment skill (#1553)", source: "Skills", kind: .officialAnnouncement),
            item("c", "A note on agents", source: "Voice", kind: .commentary),
        ]
        for collection in [NewsCollection?.none, .release, .voice, .status, .model, .retirement] {
            for query in ["", "   ", "\n\t", "codex 0.157", "(#1553)", "skill", "voice", "  Codex  "] {
                XCTAssertEqual(NewsDiscovery.stories(items, collection: collection, query: query),
                               earlierStories(items, collection: collection, query: query),
                               "\(collection?.rawValue ?? "all") “\(query)”")
            }
        }
        XCTAssertEqual(NewsDiscovery.stories(items, query: "codex 0.157").map(\.id), ["a"], "A bare version is found under the name it's shown with")
        XCTAssertTrue(NewsDiscovery.stories(items, query: "(#1553)").isEmpty, "A pull request number isn't shown, so it isn't searched")
    }
}
