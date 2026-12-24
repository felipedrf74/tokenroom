import Foundation

enum NewsFollowingGroup: String, CaseIterable, Hashable, Sendable {
    case all, tools, voices, status

    var desktopLabel: String {
        switch self {
        case .all: "All"
        case .tools: "Tools & labs"
        case .voices: "Voices"
        case .status: "Status"
        }
    }

    var mobileLabel: String {
        switch self {
        case .all: "All sources"
        case .tools: "Tools & labs"
        case .voices: "Curated voices"
        case .status: "Provider status"
        }
    }
}

struct NewsLabChoice: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
}

struct NewsFollowingResults: Sendable {
    var tools: [FeedSource]
    var labs: [NewsLabChoice]
    var voices: [NewsVoice]
    var discussion: [NewsVoice]
    var statuses: [FeedSource]

    init(vendorChoices: [(id: String, name: String)], query: String = "") {
        tools = FeedSource.toggles.filter { NewsSearch.matches(query, title: $0.name, source: "") }
        labs = vendorChoices.filter { NewsSearch.matches(query, title: $0.name, source: "") }
            .map { NewsLabChoice(id: $0.id, name: $0.name) }
        voices = NewsVoice.catalog.filter { $0.role == .voice && NewsSearch.matches(query, title: $0.name, source: "") }
        discussion = NewsVoice.catalog.filter { $0.role == .discussion && NewsSearch.matches(query, title: $0.name, source: "") }
        statuses = NewsStatusSource.catalog.filter { NewsSearch.matches(query, title: $0.name, source: "") }
    }

    func hasMatches(in group: NewsFollowingGroup) -> Bool {
        switch group {
        case .all: !tools.isEmpty || !labs.isEmpty || !voices.isEmpty || !discussion.isEmpty || !statuses.isEmpty
        case .tools: !tools.isEmpty || !labs.isEmpty
        case .voices: !voices.isEmpty || !discussion.isEmpty
        case .status: !statuses.isEmpty
        }
    }

    static func suggestedSourceIDs(for providers: Set<String>) -> Set<String> {
        Set(FeedSource.toggles.filter { $0.provider.map { providers.contains($0.rawValue) } ?? false }.map(\.id))
    }

    static func initials(for name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}

@MainActor
final class NewsTodayPlan {
    private struct Visit: Equatable {
        var baseline: Date
        var generation: Int
        var refresh: Int
    }

    private struct Follows: Equatable {
        var sources, vendors, voices, statuses: Set<String>
        var limits: NewsBriefingLimits
    }

    private struct Content {
        var models: [ModelRelease]
        var stories: [String: [FeedItem]]
        var statuses: [String: [FeedItem]]

        init(_ cache: NewsCache, sources: [FeedSource]) {
            models = cache.models
            stories = [:]
            statuses = [:]
            for source in sources {
                if source.kind == .officialStatus { statuses[source.id] = cache.items[source.id] }
                else { stories[source.id] = cache.items[source.id] }
            }
        }

        func hasSameStatuses(as other: Content) -> Bool { Self.areSame(statuses, other.statuses) }

        private static func areSame(_ a: [String: [FeedItem]], _ b: [String: [FeedItem]]) -> Bool {
            a == b || (a.count == b.count && a.allSatisfy { id, items in b[id].map { items.elementsEqual($0, by: isSame) } == true })
        }

        private static func isSame(_ a: FeedItem, _ b: FeedItem) -> Bool {
            a.id == b.id && a.title == b.title && a.link == b.link && a.sortDate == b.sortDate && a.updatedAt == b.updatedAt
                && a.excerpt == b.excerpt && a.observedUpdates == b.observedUpdates && a.categories == b.categories && a.referencedURLs == b.referencedURLs
        }

        func matches(_ other: Content, vendors: Set<String>, since start: Date) -> Bool {
            guard Self.areSame(stories, other.stories) else { return false }
            if models == other.models { return true }
            func relevant(_ models: [ModelRelease]) -> [ModelRelease] {
                models.filter {
                    vendors.contains($0.vendor)
                        && ($0.created >= start.addingTimeInterval(-NewsEditions.topStoryAge) || $0.expires.map { $0 > start } == true)
                }
            }
            return relevant(models) == relevant(other.models)
        }
    }

    private struct Plan {
        var visit: Visit
        var follows: Follows
        var startedAt: Date
        var readIDs: Set<String>
        var names: NewsModelNames
        var suggestedProviders: Set<String>
        var providersLoaded: Bool
        var sources: [FeedSource]
        var content: Content
        var briefing: NewsBriefing
    }

    private var current: Plan?
    private(set) var buildCount = 0

    func briefing(
        for news: NewsStore,
        library: NewsLibrary,
        suggestedProviders: Set<String>,
        providersLoaded: Bool = true,
        limits: NewsBriefingLimits,
        visitGeneration: Int = 0,
        refreshGeneration: Int = 0,
        now: Date = .now
    ) -> NewsBriefing {
        let visit = Visit(baseline: news.visitBaseline, generation: visitGeneration, refresh: refreshGeneration)
        let follows = Follows(sources: news.followedSources, vendors: news.followedVendors, voices: news.followedVoices,
                              statuses: news.followedStatusSources, limits: limits)
        let previous = current.flatMap { $0.visit == visit ? $0 : nil }
        let sources = current.flatMap { $0.follows == follows ? $0.sources : nil } ?? news.sources
        let content = Content(news.cache, sources: sources)
        let readIDs = previous?.readIDs ?? library.allReadIDs
        let names = previous?.names ?? NewsModelNames(catalog: news.cache.knownModelNames)
        let kept = previous.flatMap { $0.suggestedProviders.isEmpty || (providersLoaded && !$0.providersLoaded) ? nil : $0 }
        let providers = kept?.suggestedProviders ?? suggestedProviders

        func build() -> NewsBriefing {
            NewsBriefing.build(
                models: news.models(), retiring: news.retiringModels(), announcements: news.allAnnouncements, sources: sources,
                context: NewsRankingContext(now: now, suggestedProviderIDs: providers, followedVendors: news.followedVendors,
                                            readIDs: readIDs, visitBaseline: news.visitBaseline, names: names),
                limits: limits
            )
        }

        if var plan = previous, plan.follows == follows, plan.suggestedProviders == providers,
           content.matches(plan.content, vendors: follows.vendors, since: plan.startedAt) {
            if !content.hasSameStatuses(as: plan.content) || plan.briefing.statusChangesAt.map({ now > $0 }) == true {
                plan.briefing.takeStatus(from: build())
            }
            plan.briefing.refreshStatusReasons(now: now)
            plan.content = content
            plan.providersLoaded = kept?.providersLoaded ?? providersLoaded
            current = plan
            return plan.briefing
        }

        let built = build()
        buildCount += 1
        current = Plan(visit: visit, follows: follows, startedAt: previous?.startedAt ?? now, readIDs: readIDs, names: names,
                       suggestedProviders: providers, providersLoaded: kept?.providersLoaded ?? providersLoaded, sources: sources, content: content, briefing: built)
        return built
    }
}
