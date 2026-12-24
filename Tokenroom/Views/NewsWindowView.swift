import SwiftUI

typealias NewsSection = NewsFilter

extension NewsFilter {
    static let defaultsKey = "macNewsSection"

    var symbol: String {
        switch self {
        case .today: "newspaper"
        case .models: "cpu"
        case .announcements: "megaphone"
        case .retiring: "hourglass"
        }
    }
}

enum NewsPage: Hashable {
    case destination(NewsDestination)
    case filter(NewsFilter)
    case lab(String)
    case tool(String)

    init(_ section: NewsSection) {
        self = section == .today ? .destination(.today) : .filter(section)
    }
}

@Observable
@MainActor
final class NewsPageRequest {
    private(set) var page: NewsPage = .destination(.today)
    private(set) var count = 0

    func open(_ page: NewsPage) {
        self.page = page
        count += 1
    }
}

struct NewsWindowView: View {
    @Bindable var store: QuotaStore
    var request: NewsPageRequest?
    var onOpenSettings: () -> Void
    @AppStorage(NewsSection.defaultsKey) private var savedFilter: NewsFilter = .today
    @State private var page: NewsPage?
    @State private var search = ""
    @State private var library = NewsRuntime.library()
    @State private var skills: SkillsStore
    @State private var todayPlan = NewsTodayPlan()
    @State private var visitGeneration = 0
    @State private var refreshGeneration = 0
    @State private var stackReset = 0
    @State private var collectionsExpanded = true
    @State private var labsExpanded = true
    @State private var toolsExpanded = false

    init(store: QuotaStore, request: NewsPageRequest? = nil, onOpenSettings: @escaping () -> Void, page: NewsPage? = nil) {
        self.store = store; self.request = request; self.onOpenSettings = onOpenSettings
        _page = State(initialValue: page)
        let skills = NewsRuntime.skillsStore()
        skills.allowsRefresh = { [weak store] in store?.settings.newsEnabled == true }
        _skills = State(initialValue: skills)
    }
    var body: some View {
        Group {
            if store.settings.newsEnabled, let news = store.news { content(news) }
            else {
                VStack(spacing: 16) {
                    Image(systemName: "newspaper").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Your AI briefing").font(.title.weight(.semibold))
                    Text("Official updates, public articles and skills. Sources are public; your usage stays private.").foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                    Button("Turn On News") { store.settings.newsEnabled = true; Task { await store.refreshNews(force: true) } }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(32)
            }
        }.frame(minWidth: 820, idealWidth: 1160, minHeight: 560, idealHeight: 800)
            .onChange(of: request?.count, initial: true) {
                guard let request, request.count > 0 else { return }
                search = ""
                page = request.page
                stackReset += 1
            }
    }
    private func content(_ news: NewsStore) -> some View {
        NavigationSplitView {
            List(selection: $page) {
                Section {
                    ForEach(NewsDestination.allCases) { item in Label(item.rawValue, systemImage: item.symbol).tag(NewsPage.destination(item)).listItemTint(.monochrome) }
                }
                Section(isExpanded: $collectionsExpanded) {
                        ForEach(NewsFilter.allCases.filter { $0 != .today }) { item in Label(item == .retiring ? "Retirements" : item.rawValue, systemImage: item.symbol).tag(NewsPage.filter(item)).listItemTint(.monochrome) }
                        Label("Voices", systemImage: "quote.bubble").tag(NewsPage.tool("voices")).listItemTint(.monochrome)
                        Label("Status", systemImage: "waveform.path.ecg").tag(NewsPage.tool("status")).listItemTint(.monochrome)
                } header: { Text("Collections") }
                Section("Sources") {
                    DisclosureGroup("Model labs", isExpanded: $labsExpanded) {
                        ForEach(news.vendorChoices.filter { news.followedVendors.contains($0.id) }, id: \.id) { lab in
                            HStack(spacing: 10) { LabMark(vendor: lab.id, name: lab.name, size: 20); Text(lab.name) }.tag(NewsPage.lab(lab.id))
                        }
                    }
                    DisclosureGroup("Tools", isExpanded: $toolsExpanded) {
                        ForEach(FeedSource.toggles.filter { news.followedSources.contains($0.id) }) { source in
                            HStack(spacing: 10) { NewsSourceMark(sourceID: source.id, name: source.name, size: 20); Text(source.name) }.tag(NewsPage.tool(source.id))
                        }
                    }
                }
            }.listStyle(.sidebar).navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            NavigationStack {
                detail(news)
                    .navigationTitle(title)
                    .navigationSubtitle(subtitle(news))
            }
            .toolbar {
                NewsWindowToolbar(commands: windowCommands(news))
            }.id("\(String(describing: page))-\(stackReset)")
        }
        .environment(\.newsWindowCommands, windowCommands(news))
        .onAppear { if page == nil { page = request?.page ?? NewsPage(savedFilter) } }
        .onChange(of: page) { oldPage, newPage in
            search = ""
            if case .filter(let filter)? = newPage { savedFilter = filter }
            if oldPage != nil, oldPage != newPage, (newPage == .destination(.today) || newPage == .filter(.today)) {
                visitGeneration += 1
            }
        }
    }
    private func windowCommands(_ news: NewsStore) -> NewsWindowCommands {
        NewsWindowCommands(isChecking: news.isRefreshing || skills.isShelfRefreshing, checkNow: {
            Task {
                if page == .destination(.skills) { await skills.show(skills.shelf, force: true) }
                else {
                    await store.refreshNews(force: true, waitsForFollowUp: true)
                    refreshGeneration += 1
                }
            }
        }, openSettings: onOpenSettings, settingsEnabled: !NewsRuntime.isInert())
    }
    @ViewBuilder private func detail(_ news: NewsStore) -> some View {
        switch page ?? .destination(.today) {
        case .destination(let destination): reader(news, destination: destination)
        case .filter(.today): reader(news, destination: .today)
        case .filter(.models): NewsCollectionView(news: news, library: library, collection: .model)
        case .filter(.announcements): NewsCollectionView(news: news, library: library, collection: .release)
        case .filter(.retiring): NewsCollectionView(news: news, library: library, collection: .retirement)
        case .lab(let vendor): NewsCollectionView(news: news, library: library, collection: .model, vendorID: vendor)
        case .tool(let id):
            if id == "voices" { NewsCollectionView(news: news, library: library, collection: .voice) }
            else if id == "status" { NewsCollectionView(news: news, library: library, collection: .status) }
            else if let source = FeedSource.toggles.first(where: { $0.id == id || $0.name == id }) { NewsSourceDetail(news: news, library: library, source: source) }
            else { ContentUnavailableView("Source unavailable", systemImage: "newspaper") }
        }
    }
    private func reader(_ news: NewsStore, destination: NewsDestination) -> some View {
        GeometryReader { viewport in
            ScrollView {
                NewsReaderContent(news: news, library: library, skills: skills, destination: destination, query: search,
                                  suggestedProviders: Set(store.statuses.compactMap { provider, status in status.snapshot == nil ? nil : provider.rawValue }),
                                  providersLoaded: !store.statuses.contains { $1 == .loading && store.settings.isEnabled($0) },
                                  todayPlan: todayPlan, visitGeneration: visitGeneration, refreshGeneration: refreshGeneration)
                    .environment(\.macNewsAvailableWidth, max(0, min(1160, viewport.size.width) - 48))
                    .padding(24).frame(maxWidth: 1160, alignment: .leading).frame(maxWidth: .infinity)
            }
        }.searchable(text: $search, placement: .toolbar, prompt: destination == .skills ? "Search these skills" : "Search titles and sources")
    }
    private var title: String {
        switch page ?? .destination(.today) {
        case .destination(let item): item.rawValue
        case .filter(.retiring): "Retirements"
        case .filter(let item): item.rawValue
        case .lab(let id): store.news?.vendorChoices.first { $0.id == id }?.name ?? id
        case .tool(let id): FeedSource.toggles.first { $0.id == id }?.name ?? id.capitalized
        }
    }
    private func subtitle(_ news: NewsStore) -> String {
        switch page ?? .destination(.today) {
        case .destination(.today), .filter(.today):
            return Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day())
        case .destination(.following):
            let total = news.sources.count + news.followedVendors.count
            return total == 0 ? "No sources followed" : "\(total) followed on this Mac"
        case .destination(.skills):
            return skills.shelfCheckedAt.map { "ClawHub · Checked \(RelativeTime.ago($0))" } ?? "ClawHub"
        case .destination(.saved):
            return library.saved.isEmpty ? "Saved on this Mac" : "\(library.saved.count) \(library.saved.count == 1 ? "item" : "items") on this Mac"
        case .filter(.models):
            return "\(news.models().count) models"
        case .filter(.announcements):
            return "\(NewsDiscovery.stories(news.allAnnouncements, collection: .release).count) releases"
        case .filter(.retiring):
            return "\(news.retiringModels().count) upcoming"
        case .lab(let id):
            return "\(news.models(all: true).filter { $0.vendor == id }.count) models"
        case .tool(let id):
            if id == "voices" { return "\(NewsDiscovery.stories(news.allAnnouncements, collection: .voice).count) articles" }
            if id == "status" { return "\(NewsDiscovery.stories(news.allAnnouncements, collection: .status).count) reports" }
            return ""
        }
    }
}
