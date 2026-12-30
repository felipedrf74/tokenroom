import SwiftUI

enum AppTab: Hashable {
    case usage
    case news
    case settings
}

struct RootView: View {
    @Bindable var store: MobileStore
    let news: MobileNews
    @State private var showsOnboarding = false
    @State private var tab: AppTab = .usage
    @State private var usagePath: [String] = []
    @State private var settingsPath: [SettingsRoute] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            #if DEBUG
            if let page = UserDefaults.standard.string(forKey: "TokenroomGallery"), page == "breakdown" {
                UsageBreakdownGallery()
            } else if let page = UserDefaults.standard.string(forKey: "TokenroomGallery") {
                WidgetGalleryView(cache: store.drivesDeviceServices ? (PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults) ?? SampleData.cache()) : SampleData.cache(), page: page)
            } else {
                tabs
            }
            #else
            tabs
            #endif
        }
        .modifier(SnapshotAppearanceMarker())
    }

    private var tabs: some View {
        let unseenCount = news.unseenCount
        return TabView(selection: $tab) {
            Tab("Usage", systemImage: "gauge.with.dots.needle.50percent", value: .usage) {
                UsageView(store: store, path: $usagePath, openAlerts: {
                    tab = .settings
                    settingsPath = [.alerts]
                })
                .tint(TokenroomTokens.control)
            }
            Tab("News", systemImage: "newspaper", value: .news) {
                if let reader = news.reader {
                    NewsView(news: reader.store, store: store, library: reader.library, skills: reader.skills, openAlerts: {
                        tab = .settings
                        settingsPath = [.alerts]
                    })
                    .tint(TokenroomTokens.control)
                } else {
                    MobileNewsPalette.canvas.ignoresSafeArea()
                }
            }
            .badge(tab == .news ? 0 : unseenCount)
            Tab("Settings", systemImage: "gearshape", value: .settings) {
                MobileSettingsView(store: store, path: $settingsPath)
                    .tint(TokenroomTokens.control)
            }
        }
        .tint(.primary)
        .sheet(isPresented: $showsOnboarding, onDismiss: store.finishOnboarding) {
            OnboardingView(store: store)
        }
        .onAppear {
            showsOnboarding = !store.hasOnboarded
            #if DEBUG
            if let link = UserDefaults.standard.string(forKey: "TokenroomOpen").flatMap(URL.init(string:)) {
                open(link)
            }
            if store.drivesDeviceServices, let id = UserDefaults.standard.string(forKey: "TokenroomFollow") {
                let reading = store.reading(id: id)
                let provider = reading?.provider
                let window = provider.flatMap { LiveActivities.candidate(in: $0) }
                Task {
                    do {
                        var started: Bool?
                        if let provider, let window {
                            let pace = UsageRanking.pace(for: window, in: provider, history: reading?.history[window.id])
                            started = try await LiveActivities.start(provider, window: window, pace: pace)
                        }
                        NSLog("%@", "TokenroomFollow \(id): enabled=\(LiveActivities.isEnabled) window=\(window?.id ?? "none") started=\(String(describing: started))")
                    } catch {
                        NSLog("%@", "TokenroomFollow \(id): \(error)")
                    }
                }
            }
            #endif
        }
        .onOpenURL(perform: open)
        .onReceive(NotificationCenter.default.publisher(for: WatchLink.openConnectRequest)) { _ in
            open(DeepLink.connect.url)
        }
        .task(id: scenePhase == .background) {
            if scenePhase != .background { _ = await news.load() }
        }
        .onChange(of: unseenCount) { _, count in news.rememberUnseen(count) }
        .onChange(of: tab, initial: true) { _, _ in updateVisit() }
        .onChange(of: scenePhase) { _, phase in
            updateVisit()
            if phase != .active { store.flushWidgetReloads() }
        }
    }

    private func updateVisit() {
        guard tab == .news, scenePhase != .background else {
            news.store?.endVisit()
            return
        }
        guard news.reader == nil else {
            news.store?.beginVisit()
            return
        }
        Task {
            await news.openReader()
            if tab == .news, scenePhase != .background { news.store?.beginVisit() }
        }
    }

    private func open(_ url: URL) {
        guard let link = DeepLink(url) else { return }
        showsOnboarding = false
        switch link {
        case .usage:
            tab = .usage
            usagePath = []
            guard store.allowsExternalEffects else { return }
            Task { await store.refresh() }
        case .provider(let id):
            tab = .usage
            usagePath = [id]
        case .news:
            tab = .news
        case .settings:
            tab = .settings
            settingsPath = []
        case .keys:
            tab = .settings
            settingsPath = [.keys]
        case .alerts:
            tab = .settings
            settingsPath = [.alerts]
        case .widgets:
            tab = .settings
            settingsPath = [.widgets]
        case .connect:
            tab = .settings
            settingsPath = store.connectOnIPhone ? [.connect] : []
        }
    }
}
