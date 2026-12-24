import SwiftUI

struct NewsView: View {
    @Bindable var news: NewsStore
    @Bindable var store: MobileStore
    @Bindable var library: NewsLibrary
    @Bindable var skills: SkillsStore
    var openAlerts: () -> Void = {}
    @AppStorage("newsDestination") private var destination: NewsDestination = .today
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var showsSearch = false
    @FocusState private var searchFocused: Bool
    @State private var showsSourceHealth = false
    @State private var selectedCollection: NewsCollection?
    @State private var todayPlan = NewsTodayPlan()
    @State private var visitGeneration = 0
    @State private var refreshGeneration = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    selector
                    if showsSearch {
                        searchBar
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Color.clear.frame(height: 0).id("news-top")
                            NewsReaderContent(news: news, library: library, skills: skills, destination: destination, query: search,
                                              suggestedProviders: Set(store.readings.map { $0.provider.id }),
                                              providersLoaded: store.lastRefresh != nil && !store.isRefreshing,
                                              todayPlan: todayPlan, visitGeneration: visitGeneration, refreshGeneration: refreshGeneration)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 24)
                    }
                    .refreshable { await triggerRefresh() }
                    .onChange(of: destination) { oldValue, newValue in
                        search = ""
                        searchFocused = false
                        showsSearch = false
                        if oldValue != .today, newValue == .today {
                            visitGeneration += 1
                        }
                        if reduceMotion {
                            proxy.scrollTo("news-top", anchor: .top)
                        } else {
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo("news-top", anchor: .top)
                            }
                        }
                    }
                }
            }
            .background(MobileNewsPalette.canvas)
            .navigationTitle("News")
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarRole(.editor)
            .navigationDestination(isPresented: $showsSourceHealth) {
                MobileNewsSourceHealthDetail(news: news, library: library)
            }
            .navigationDestination(item: $selectedCollection) { collection in
                NewsCollectionView(news: news, library: library, collection: collection)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Search News", systemImage: "magnifyingglass") {
                        toggleSearch()
                    }
                    Menu {
                        Button("Check now", systemImage: "arrow.clockwise") {
                            Task { await triggerRefresh() }
                        }
                        .disabled(news.isRefreshing || skills.isShelfRefreshing)
                        Button("Source health", systemImage: "waveform.path.ecg") {
                            showsSourceHealth = true
                        }
                        Button("Model alerts…", systemImage: "bell") {
                            openAlerts()
                        }
                        Divider()
                        Menu("Browse collections", systemImage: "square.grid.2x2") {
                            ForEach(NewsCollection.allCases) { collection in
                                Button(collection.rawValue) {
                                    selectedCollection = collection
                                }
                            }
                        }
                    } label: {
                        Label("News options", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .task(id: keepsNewsCurrent) {
            guard keepsNewsCurrent else { return }
            await news.keepCurrent(preferences: { store.alertPreferences })
        }
        .tint(.primary)
        .toggleStyle(ControlSwitchStyle())
    }

    private func toggleSearch() {
        if showsSearch {
            search = ""
            searchFocused = false
            if reduceMotion {
                showsSearch = false
            } else {
                withAnimation(.easeOut(duration: 0.16)) { showsSearch = false }
            }
        } else {
            if reduceMotion {
                showsSearch = true
            } else {
                withAnimation(.easeOut(duration: 0.16)) { showsSearch = true }
            }
            searchFocused = true
        }
    }

    private var searchPrompt: String {
        destination == .skills ? "Search these skills" : "Search titles and sources"
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(searchPrompt, text: $search)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                if !search.isEmpty {
                    Button {
                        search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, search.isEmpty ? 10 : 0)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
            Button("Cancel") { toggleSearch() }
                .font(.subheadline)
                .foregroundStyle(TokenroomTokens.newsAction)
                .frame(minHeight: 44)
        }
    }

    private func triggerRefresh() async {
        if destination == .skills {
            await skills.show(skills.shelf, force: true)
        } else if destination != .saved {
            await news.refresh(maxAge: 0, preferences: store.alertPreferences, notifies: false, waitsForFollowUp: true)
            refreshGeneration += 1
        }
    }

    private var subtitle: String {
        switch destination {
        case .today:
            let day = Date.now.formatted(.dateTime.month(.abbreviated).day())
            if news.problem(for: .today) != nil {
                return typeSize.isAccessibilitySize ? "\(day) · Check sources" : "\(day) · Some sources need attention"
            }
            let summary = NewsSourceFreshness(cache: news.cache, sources: news.sources)
            if summary.totalCount == 0 {
                return typeSize.isAccessibilitySize ? day : Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day())
            }
            return typeSize.isAccessibilitySize ? "\(day) · \(summary.totalCount) sources" : "\(day) · \(summary.caption)"
        case .following:
            let total = news.sources.count + news.followedVendors.count
            return total == 0 ? "No sources followed" : "\(total) followed"
        case .skills:
            return skills.shelfCheckedAt.map { "ClawHub · Checked \(RelativeTime.ago($0))" } ?? "ClawHub"
        case .saved:
            return library.saved.isEmpty ? "Saved on this iPhone" : "\(library.saved.count) \(library.saved.count == 1 ? "item" : "items") saved"
        }
    }

    private var keepsNewsCurrent: Bool {
        scenePhase == .active && destination != .saved && destination != .skills
    }

    @ViewBuilder private var selector: some View {
        if typeSize.isAccessibilitySize {
            Menu {
                ForEach(NewsDestination.allCases) { item in Button(item.rawValue, systemImage: item.symbol) { destination = item } }
            } label: {
                HStack(spacing: 6) {
                    Label(destination.rawValue, systemImage: destination.symbol)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("News section: \(destination.rawValue)")
        } else {
            Picker("News destination", selection: $destination) {
                ForEach(NewsDestination.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
        }
    }
}

private struct ControlSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(TokenroomTokens.control)
    }
}
