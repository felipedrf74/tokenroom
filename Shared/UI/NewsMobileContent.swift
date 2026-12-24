import SwiftUI

#if os(iOS)
struct MobileNewsReaderContent: View {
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
    @State private var browsedCollection: NewsCollection?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch destination {
            case .today: if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { today } else { results }
            case .following: MobileNewsFollowing(news: news, library: library, query: query, suggestedProviders: suggestedProviders)
            case .skills: MobileNewsSkillsShelf(skills: skills, library: library, query: query, suggestedProviders: suggestedProviders)
            case .saved: MobileNewsSavedList(library: library, query: query)
            }
        }
    }
    @ViewBuilder private var today: some View {
        let briefing = (todayPlan ?? fallbackPlan).briefing(
            for: news,
            library: library,
            suggestedProviders: suggestedProviders,
            providersLoaded: providersLoaded,
            limits: .mobile,
            visitGeneration: visitGeneration,
            refreshGeneration: refreshGeneration
        )
        if (!briefing.isEmpty && news.problem(for: .today) != nil) || news.isRefreshing {
            MobileNewsFreshnessView(news: news, library: library)
        }
        if !briefing.activeStatus.isEmpty {
            MobileNewsActiveStatusStrip(stories: briefing.activeStatus, overflow: briefing.activeStatusOverflow, news: news, library: library)
        }
        if let lead = briefing.lead {
            switch lead {
            case .story(let hero): MobileNewsHero(item: hero.item, news: news, library: library, briefingStory: hero)
            case .model(let model): MobileNewsModelHero(model: model, news: news, library: library)
            }
        }
        if !briefing.topStories.isEmpty {
            briefingShelf("Top stories", collection: .release, stories: briefing.topStories)
        }
        if !briefing.newModels.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                NewsShelf(title: "New models") { NewsCollectionView(news: news, library: library, collection: .model) }
                MobileNewsModelList(models: briefing.newModels, news: news, library: library)
            }
        }
        if !briefing.toolReleases.isEmpty {
            briefingShelf("Tool releases", collection: .release, stories: briefing.toolReleases)
        }
        if !briefing.voices.isEmpty {
            briefingShelf("Voices & analysis", collection: .voice, stories: briefing.voices)
        }
        if !briefing.industry.isEmpty {
            briefingShelf("Industry & research", collection: .voice, stories: briefing.industry)
        }
        if !briefing.retiring.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                NewsShelf(title: "Retiring soon") { NewsCollectionView(news: news, library: library, collection: .retirement) }
                MobileNewsModelList(models: briefing.retiring, news: news, library: library)
            }
        }
        if !briefing.recentStatus.isEmpty {
            briefingShelf("Recent status", collection: .status, stories: briefing.recentStatus)
        }
        if briefing.isEmpty {
            emptyToday
        } else {
            Text("Original sources · Personal reset times are in Usage")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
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
            if news.problem(for: .today) != nil {
                NewsNavigationLink {
                    MobileNewsSourceHealthDetail(news: news, library: library)
                } label: { NewsLinkLabel(title: "Source health") }
                    .buttonStyle(.plain)
            }
            NewsNavigationLink {
                ScrollView { MobileNewsFollowing(news: news, library: library, suggestedProviders: suggestedProviders).padding(16) }
                    .newsReaderCanvas().navigationTitle("Following").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            } label: { NewsLinkLabel(title: "Choose what to follow") }
                .buttonStyle(.plain)
            Menu {
                ForEach(NewsCollection.allCases) { collection in
                    Button(collection.rawValue) { browsedCollection = collection }
                }
            } label: { NewsLinkLabel(title: "Browse collections", symbol: "chevron.up.chevron.down") }
        }
        .frame(maxWidth: .infinity)
        .navigationDestination(item: $browsedCollection) { collection in
            NewsCollectionView(news: news, library: library, collection: collection)
        }
    }
    private func briefingShelf(_ title: String, collection: NewsCollection, stories: [NewsBriefingStory]) -> some View {
        let map = Dictionary(stories.map { ($0.id, $0) }) { first, _ in first }
        return VStack(alignment: .leading, spacing: 4) {
            NewsShelf(title: title) { NewsCollectionView(news: news, library: library, collection: collection) }
            MobileNewsStoryList(items: stories.map(\.item), news: news, library: library, briefingStories: map)
        }
    }
    @ViewBuilder private var results: some View {
        let stories = NewsDiscovery.stories(news.allAnnouncements, query: query)
        let models = news.models().filter { NewsSearch.matches(query, title: $0.name, source: $0.vendorName) }
        let saved = library.saved.filter { NewsSearch.matches(query, title: $0.title, source: $0.publisher) }
        if stories.isEmpty, models.isEmpty, saved.isEmpty { ContentUnavailableView.search(text: query) }
        if !stories.isEmpty { MobileNewsStoryList(items: stories, news: news, library: library) }
        if !models.isEmpty {
            Text("Models").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            MobileNewsModelList(models: models, news: news, library: library)
        }
        if !saved.isEmpty {
            Text("Saved").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ForEach(saved) { item in
                NewsNavigationLink { NewsSavedDetail(item: item, library: library) } label: {
                    Label(item.title, systemImage: "bookmark.fill").frame(minHeight: 44).multilineTextAlignment(.leading)
                }
            }
        }
    }
}

struct MobileNewsFreshnessView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let summary = NewsSourceFreshness(cache: news.cache, sources: news.sources, now: context.date)
            let problem = news.problem(for: .today)
            let articleCaption = summary.totalCount == 0 ? "No article feeds followed" : summary.caption
            let statusLabel = problem ?? articleCaption
            NewsNavigationLink {
                MobileNewsSourceHealthDetail(news: news, library: library)
            } label: {
                MobileNewsPanel(verticalPadding: 10) {
                    let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
                    let needsAttention = problem != nil
                    layout {
                        HStack(spacing: 8) {
                            if news.isRefreshing { ProgressView().controlSize(.small).accessibilityLabel("Checking sources") }
                            else if problem != nil { Image(systemName: "exclamationmark.triangle").font(.footnote).foregroundStyle(TokenroomTokens.accentText) }
                            Text(problem ?? (news.isRefreshing ? "Checking your sources…" : articleCaption))
                                .font(.footnote).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(needsAttention ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 4) {
                            Text("Details").font(.footnote)
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        }.foregroundStyle(.secondary)
                    }.frame(minHeight: 36).contentShape(Rectangle())
                }
            }.buttonStyle(.plain)
                .accessibilityLabel(statusLabel + (statusLabel.hasSuffix(".") ? " " : ". ") + "Source check details")
        }
    }
}

struct MobileNewsSourceHealthDetail: View {
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let summary = NewsSourceFreshness(cache: news.cache, sources: news.sources)
                Text(summary.totalCount == 0 ? "No article feeds followed" : "Article feeds · " + summary.caption).font(.headline)
                if let date = news.cache.modelsFetchedAt { Text("Models checked \(RelativeTime.ago(date))").font(.subheadline).foregroundStyle(.secondary) }
                else { Text("Model catalog not checked yet").font(.subheadline).foregroundStyle(.secondary) }
                if let problem = news.problem(for: .today) {
                    Text(problem).font(.subheadline)
                    if !news.allAnnouncements.isEmpty || !news.models().isEmpty { Text("Previous items remain available.").foregroundStyle(.secondary) }
                    Button("Retry failed sources") {
                        let ids = summary.failedIDs.union(news.cache.modelsFailedAt != nil ? [ModelFeed.id] : [])
                        Task { await news.retrySources(ids, waitsForFollowUp: true) }
                    }.frame(minHeight: 44).disabled(news.isRefreshing)
                }
                MobileNewsFollowing(news: news, library: library)
            }.padding(16)
        }.newsReaderCanvas().navigationTitle("Source health").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
    }
}
#endif
