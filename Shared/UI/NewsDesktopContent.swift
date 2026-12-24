import SwiftUI

#if os(macOS)
extension EnvironmentValues {
    @Entry var macNewsAvailableWidth: CGFloat = 600
}

struct MacNewsReaderContent: View {
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    @Bindable var skills: SkillsStore
    var destination: NewsDestination
    var query: String
    var suggestedProviders: Set<String> = []
    var providersLoaded = true
    var todayPlan: NewsTodayPlan? = nil
    var visitGeneration = 0
    var refreshGeneration = 0
    @State private var fallbackPlan = NewsTodayPlan()
    @Environment(\.macNewsAvailableWidth) private var availableWidth
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            switch destination {
            case .today:
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { today }
                else { results }
            case .following: MacNewsFollowing(news: news, library: library, query: query, suggestedProviders: suggestedProviders)
            case .skills: MacNewsSkillsShelf(skills: skills, library: library, query: query, suggestedProviders: suggestedProviders)
            case .saved: MacNewsSavedList(library: library, query: query)
            }
        }.controlSize(.regular)
    }
    @ViewBuilder private var today: some View {
        let briefing = (todayPlan ?? fallbackPlan).briefing(
            for: news,
            library: library,
            suggestedProviders: suggestedProviders,
            providersLoaded: providersLoaded,
            limits: .mac,
            visitGeneration: visitGeneration,
            refreshGeneration: refreshGeneration
        )
        if !briefing.isEmpty || !news.sources.isEmpty || !news.followedVendors.isEmpty || news.isRefreshing {
            MacNewsFreshnessView(news: news, library: library)
        }
        if !briefing.activeStatus.isEmpty {
            MacNewsActiveStatusStrip(stories: briefing.activeStatus, overflow: briefing.activeStatusOverflow, news: news, library: library)
        }
        let hasLead = briefing.lead != nil
        let hasModels = !briefing.newModels.isEmpty
        let hasTools = !briefing.toolReleases.isEmpty
        let hasVoices = !briefing.voices.isEmpty
        let hasIndustry = !briefing.industry.isEmpty
        let hasRetiring = !briefing.retiring.isEmpty
        if let lead = briefing.lead {
            switch lead {
            case .story(let hero):
                if availableWidth >= 760, !briefing.topStories.isEmpty {
                    HStack(alignment: .top, spacing: 24) {
                        MacNewsHero(item: hero.item, news: news, library: library, briefingStory: hero).frame(width: availableWidth - 349)
                        Divider()
                        topStoriesPanel(briefing.topStories).frame(width: 300)
                    }.fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 24) {
                        MacNewsHero(item: hero.item, news: news, library: library, briefingStory: hero)
                            .frame(maxWidth: briefing.topStories.isEmpty ? 740 : .infinity, alignment: .leading)
                        if !briefing.topStories.isEmpty { topStoriesPanel(briefing.topStories) }
                    }
                }
            case .model(let model):
                MacNewsModelHero(model: model, news: news, library: library)
                    .frame(maxWidth: 740, alignment: .leading)
            }
        }
        if hasModels {
            if hasLead { Divider() }
            MacNewsPanel(spacing: 12) {
                MacNewsSectionHeading(title: "New models") { NewsCollectionView(news: news, library: library, collection: .model) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), spacing: 20, alignment: .top)], alignment: .leading, spacing: 16) {
                    ForEach(briefing.newModels) { MacNewsModelCard(model: $0, news: news, library: library) }
                }
            }
        }
        if hasTools {
            if hasLead || hasModels { Divider() }
            briefingPanel("Tool releases", collection: .release, stories: briefing.toolReleases)
        }
        if hasVoices {
            if hasLead || hasModels || hasTools { Divider() }
            briefingPanel("Voices & analysis", collection: .voice, stories: briefing.voices)
        }
        if hasIndustry {
            if hasLead || hasModels || hasTools || hasVoices { Divider() }
            briefingPanel("Industry & research", collection: .voice, stories: briefing.industry)
        }
        if hasRetiring {
            if hasLead || hasModels || hasTools || hasVoices || hasIndustry { Divider() }
            MacNewsPanel(spacing: 12) {
                MacNewsSectionHeading(title: "Retiring soon") { NewsCollectionView(news: news, library: library, collection: .retirement) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), spacing: 20, alignment: .top)], alignment: .leading, spacing: 16) {
                    ForEach(briefing.retiring) { MacNewsModelCard(model: $0, news: news, library: library) }
                }
            }
        }
        if !briefing.recentStatus.isEmpty {
            if hasLead || hasModels || hasTools || hasVoices || hasIndustry || hasRetiring { Divider() }
            briefingPanel("Recent status", collection: .status, stories: briefing.recentStatus)
        }
        if briefing.isEmpty {
            emptyToday
        } else {
            Text("Original sources · Personal reset times are in Usage")
                .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
        }
    }
    @ViewBuilder private var emptyToday: some View {
        VStack(alignment: .center, spacing: 12) {
            if news.sources.isEmpty, news.followedVendors.isEmpty {
                ContentUnavailableView("Nothing followed yet", systemImage: "newspaper",
                                       description: Text("Choose tools, model labs, voices, or status feeds to build your briefing."))
            } else {
                let summary = NewsSourceFreshness(cache: news.cache, sources: news.sources)
                let empty = news.emptyBriefing(summary)
                ContentUnavailableView(empty.title, systemImage: empty.systemImage,
                                       description: Text(empty.message(isChecking: news.isRefreshing)))
                if let action = empty.actionTitle {
                    Button {
                        let ids = news.firstCheckIDs(summary)
                        Task { await news.retrySources(ids, waitsForFollowUp: true) }
                    } label: { NewsLinkLabel(title: action, symbol: "arrow.clockwise") }
                        .buttonStyle(.plain).disabled(news.isRefreshing)
                }
            }
            NewsNavigationLink { ScrollView { MacNewsFollowing(news: news, library: library, suggestedProviders: suggestedProviders).padding(24) }.navigationTitle("Following") } label: { NewsLinkLabel(title: "Choose what to follow") }
                .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
    private func topStoriesPanel(_ stories: [NewsBriefingStory]) -> some View {
        let map = Dictionary(stories.map { ($0.id, $0) }) { first, _ in first }
        return MacNewsPanel(spacing: 8) {
            MacNewsSectionHeading(title: "Top stories") { NewsCollectionView(news: news, library: library, collection: .release) }
            MacNewsStoryList(items: stories.map(\.item), news: news, library: library, compact: true, briefingStories: map)
        }
    }
    private func briefingPanel(_ title: String, collection: NewsCollection, stories: [NewsBriefingStory]) -> some View {
        MacNewsPanel(spacing: 8) {
            MacNewsSectionHeading(title: title) { NewsCollectionView(news: news, library: library, collection: collection) }
            briefingColumns(stories)
        }
    }
    @ViewBuilder private func briefingColumns(_ stories: [NewsBriefingStory]) -> some View {
        let map = Dictionary(stories.map { ($0.id, $0) }) { first, _ in first }
        if availableWidth >= 680, stories.count > 1 {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 28, alignment: .top), count: 2), alignment: .leading, spacing: 0) {
                ForEach(Array(stories.enumerated()), id: \.element.id) { index, story in
                    VStack(alignment: .leading, spacing: 0) {
                        if index > 1 { Divider() }
                        MacNewsStoryRow(item: story.item, news: news, library: library, briefingStory: story)
                    }
                }
            }
        } else {
            MacNewsStoryList(items: stories.map(\.item), news: news, library: library, briefingStories: map)
        }
    }
    @ViewBuilder private var results: some View {
        MacNewsHeader(title: "Search results", subtitle: "From your followed sources and saved items")
        let stories = NewsDiscovery.stories(news.allAnnouncements, query: query)
        let models = news.models().filter { NewsSearch.matches(query, title: $0.name, source: $0.vendorName) }
        let saved = library.saved.filter { NewsSearch.matches(query, title: $0.title, source: $0.publisher) }
        if stories.isEmpty, models.isEmpty, saved.isEmpty { ContentUnavailableView.search(text: query) }
        if !stories.isEmpty { MacNewsPanel { MacNewsStoryList(items: stories, news: news, library: library) } }
        if !models.isEmpty {
            Text("Models").font(.title3.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 32, alignment: .top)], alignment: .leading, spacing: 16) {
                ForEach(models) { MacNewsModelCard(model: $0, news: news, library: library) }
            }
        }
        if !saved.isEmpty {
            Text("Saved").font(.title3.weight(.semibold))
            ForEach(saved) { item in
                NewsNavigationLink { NewsSavedDetail(item: item, library: library) } label: {
                    Label(item.title, systemImage: "bookmark.fill").multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
            }
        }
    }
}

struct MacNewsFreshnessView: View {
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let summary = NewsSourceFreshness(cache: news.cache, sources: news.sources, now: context.date)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if news.isRefreshing { ProgressView().controlSize(.small).accessibilityLabel("Checking your sources") }
                    let modelsCaption = news.followedVendors.isEmpty ? nil : news.cache.modelsFetchedAt.map { "Models checked \(RelativeTime.ago($0, now: context.date))" }
                    Text([summary.caption, modelsCaption].compactMap(\.self).joined(separator: " · "))
                    Spacer(minLength: 0)
                }.font(.caption).foregroundStyle(.secondary)
                if let problem = news.problem(for: .today) {
                    HStack(alignment: .center, spacing: 12) {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        NewsNavigationLink("Details") { ScrollView { MacNewsFollowing(news: news, library: library).padding(24) }.navigationTitle("Following") }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                        Button("Retry") {
                            let ids = summary.failedIDs.union(news.cache.modelsFailedAt != nil ? [ModelFeed.id] : [])
                            Task { await news.retrySources(ids, waitsForFollowUp: true) }
                        }.controlSize(.small).disabled(news.isRefreshing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5))
                }
            }
        }
    }
}

struct MacNewsCollectionContent: View {
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var collection: NewsCollection
    var sourceID: String?
    var vendorID: String?
    @Binding var query: String
    @Binding var allLabs: Bool
    var body: some View {
        let health = news.collectionHealth(for: collection, sourceID: sourceID)
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                NewsCollectionHealthView(news: news, health: health)
                Spacer()
                if (collection == .model || collection == .retirement), vendorID == nil {
                    Toggle("All labs", isOn: $allLabs).toggleStyle(.switch).controlSize(.small).fixedSize()
                }
            }
            if collection == .model || collection == .retirement {
                let base = collection == .retirement ? news.retiringModels(all: allLabs) : news.models(all: allLabs || vendorID != nil)
                let models = base.filter { (vendorID == nil || $0.vendor == vendorID) && NewsSearch.matches(query, title: $0.name, source: $0.vendorName) }
                if models.isEmpty {
                    ContentUnavailableView(collection == .retirement ? "No upcoming retirements" : "No models found", systemImage: collection == .retirement ? "hourglass" : "sparkles", description: Text("Change the search or lab selection, or check again.")).frame(maxWidth: .infinity)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 32, alignment: .top)], alignment: .leading, spacing: 20) {
                    ForEach(models) { MacNewsModelCard(model: $0, news: news, library: library) }
                }
            } else {
                let base = NewsDiscovery.stories(news.allAnnouncements, collection: collection, query: query)
                let source = sourceID.flatMap { id in news.sources.first { $0.id == id } }
                let items = source.map { NewsDiscovery.stories(base, source: $0) } ?? base.filter { sourceID == nil || $0.sourceID == sourceID }
                if items.isEmpty {
                    ContentUnavailableView("No stories here yet", systemImage: collection == .status ? "waveform.path.ecg" : "newspaper", description: Text("Choose sources in Following, change your search, or refresh.")).frame(maxWidth: .infinity)
                } else {
                    HStack {
                        Text("\(items.count) \(items.count == 1 ? "story" : "stories")").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Mark these stories read") { library.markAllRead(items) }.buttonStyle(.plain).font(.caption).fontWeight(.medium).foregroundStyle(TokenroomTokens.newsAction)
                    }
                    MacNewsStoryList(items: items, news: news, library: library)
                }
            }
            NewsNavigationLink { ScrollView { MacNewsFollowing(news: news, library: library).padding(24) }.navigationTitle("Following") } label: { NewsLinkLabel(title: "Choose what to follow") }
                .buttonStyle(.plain)
        }.padding(24).frame(maxWidth: 1160, alignment: .leading).frame(maxWidth: .infinity)
    }
}
#endif
