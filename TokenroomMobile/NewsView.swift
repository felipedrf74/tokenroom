import SwiftUI

struct NewsView: View {
    @Bindable var news: NewsStore
    @Bindable var store: MobileStore
    @Bindable var library: NewsLibrary
    @Bindable var skills: SkillsStore
    @AppStorage("newsDestination") private var destination: NewsDestination = .today
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var search = ""
    @State private var showsSearch = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    selector
                    NewsReaderContent(news: news, library: library, skills: skills, destination: destination, query: search,
                                      suggestedProviders: Set(store.readings.map { $0.provider.id }))
                }.padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 24)
            }
            .background(MobileNewsPalette.canvas)
            .navigationTitle("News")
            .navigationSubtitle(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Search News", systemImage: "magnifyingglass") { showsSearch = true }
                    NavigationLink { NewsSettingsView(news: news, store: store) } label: { Label("News settings", systemImage: "gearshape") }
                }
            }
            .searchable(text: $search, isPresented: $showsSearch, placement: .navigationBarDrawer(displayMode: .automatic), prompt: destination == .skills ? "Search these skills" : "Search titles and sources")
            .refreshable {
                if destination == .skills { await skills.refresh(sort: skills.sort, force: true) }
                else if destination != .saved { await news.refresh(maxAge: 0, preferences: store.alertPreferences, notifies: false, waitsForFollowUp: true) }
            }
        }
        .id(destination)
        .task(id: keepsNewsCurrent) {
            guard keepsNewsCurrent else { return }
            await news.keepCurrent(preferences: { store.alertPreferences })
        }
        .onChange(of: destination) { _, _ in search = "" }
        .tint(.primary)
        .toggleStyle(ControlSwitchStyle())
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
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(MobileNewsPalette.secondary).accessibilityHidden(true)
                }
                .frame(minHeight: 44)
            }
        } else {
            Picker("News destination", selection: $destination) {
                ForEach(NewsDestination.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.vertical, 6).frame(minHeight: 44)
                .accessibilityRepresentation {
                    HStack {
                        ForEach(NewsDestination.allCases) { item in
                            Button(item.rawValue) { destination = item }
                                .accessibilityAddTraits(destination == item ? .isSelected : [])
                        }
                    }.accessibilityElement(children: .contain)
                }
        }
    }
}

struct NewsSettingsView: View {
    @Bindable var news: NewsStore
    @Bindable var store: MobileStore
    @State private var search = ""

    var body: some View {
        Form {
            Section {
                Toggle("Notify me about new models", isOn: $store.alertPreferences.newModels)
            } footer: {
                Text("One notification per batch, from the labs you follow, held until quiet hours end.")
            }
            Section("Labs") {
                ForEach(news.vendorChoices.filter { NewsSearch.matches(search, title: $0.name, source: $0.id) }, id: \.id) { vendor in
                    Toggle(vendor.name, isOn: Binding(
                        get: { news.followedVendors.contains(vendor.id) },
                        set: { isOn in
                            if isOn { news.followedVendors.insert(vendor.id) } else { news.followedVendors.remove(vendor.id) }
                        }
                    ))
                }
            }
            Section {
                ForEach(FeedSource.toggles.filter { NewsSearch.matches(search, title: $0.name, source: $0.id) }) { source in
                    Toggle(source.name, isOn: Binding(
                        get: { news.followedSources.contains(source.id) },
                        set: { isOn in
                            if isOn { news.followedSources.insert(source.id) } else { news.followedSources.remove(source.id) }
                        }
                    ))
                }
            } header: {
                Text("Announcements")
            } footer: {
                Text("Choose curated voices and provider status in Following. Saved metadata stays on this device. Public articles open in your browser.")
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search labs and sources")
        .navigationTitle("Follow")
        .navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .tint(TokenroomTokens.control)
    }
}

private struct ControlSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(TokenroomTokens.control)
    }
}
