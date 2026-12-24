#if DEBUG
import AppKit
import CloudKit
import SwiftUI

@MainActor
enum DebugSnapshots {
    private static var previewWindow: NSWindow?
    private static var previewObservers: [NSObjectProtocol] = []
    private static var previewStatusItem: StatusItemController?

    static func showNewsPreviewIfRequested() -> Bool {
        guard UserDefaults.standard.bool(forKey: "TokenroomNewsPreview") else { return false }
        guard let path = UserDefaults.standard.string(forKey: "TokenroomSnapshotNews"),
              FileManager.default.fileExists(atPath: path) else {
            NSApp.terminate(nil)
            return true
        }
        let fixture = NewsCache.load(from: URL(fileURLWithPath: path).deletingLastPathComponent())
        let suite = "TokenroomNewsPreview-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(FeedSource.catalog.map(\.id), forKey: NewsStore.Keys.knownSources)
        defaults.set(Array(Set(FeedSource.catalog.filter { fixture.items[$0.id] != nil }.map { $0.partOf ?? $0.id })), forKey: NewsStore.Keys.sources)
        defaults.set(Array(ModelFeed.defaultVendors), forKey: NewsStore.Keys.vendors)
        defaults.set(Array(ModelFeed.defaultVendors), forKey: NewsStore.Keys.knownVendors)
        defaults.set(NewsVoice.catalog.filter { $0.feed.map { fixture.items[$0.id] != nil } ?? false }.map(\.id), forKey: NewsStore.Keys.voices)
        defaults.set(NewsStatusSource.catalog.filter { fixture.items[$0.id] != nil }.map(\.id), forKey: NewsStore.Keys.status)
        defaults.set(Date.now.addingTimeInterval(-2 * 86_400).timeIntervalSince1970, forKey: NewsStore.Keys.seenAt)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: defaults)
        settings.newsEnabled = true
        let news = NewsRuntime.newsStore(inertDefaults: defaults)
        let store = QuotaStore(settings: settings, clients: [], cache: SnapshotCache(directory: scratch), relay: nil, news: news)
        news.beginVisit()
        let hosting = NSHostingController(rootView: NewsWindowView(store: store, onOpenSettings: {}, page: .destination(.today))
            .defaultAppStorage(defaults)
            .environment(\.controlActiveState, .active))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: hosting)
        window.title = "Today"
        window.titleVisibility = .visible
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        let width = UserDefaults.standard.double(forKey: "TokenroomNewsPreviewWidth")
        let height = UserDefaults.standard.double(forKey: "TokenroomNewsPreviewHeight")
        window.setContentSize(NSSize(width: width > 0 ? max(820, width) : 1160,
                                     height: height > 0 ? max(560, height) : 800))
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        if let mode = UserDefaults.standard.string(forKey: "TokenroomNewsPreviewAppearance") {
            window.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        }
        previewWindow = window
        previewObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: scratch)
        })
        previewObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            NSApp.terminate(nil)
        })
        NSApp.setActivationPolicy(.regular)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return true
    }

    static func runIfRequested() -> Bool {
        guard let path = UserDefaults.standard.string(forKey: "TokenroomSnapshots") else { return false }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = fileManager.temporaryDirectory.appendingPathComponent("TokenroomSnapshots-\(UUID().uuidString)", isDirectory: true)
        try? fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: scratch) }

        let now = Date()
        let samples = SampleData.snapshots(now: now)
        var weeks: [String: UsageHistory] = [:]
        for snapshot in samples {
            for (window, week) in SampleData.history(for: snapshot, now: now) {
                weeks[RelayHistory.key(provider: snapshot.provider.rawValue, window: window)] = week
            }
        }
        if let data = try? RelayEnvelope.encoder.encode(weeks) {
            try? data.write(to: scratch.appendingPathComponent(HistoryStore.fileName))
        }
        if let news = UserDefaults.standard.string(forKey: "TokenroomSnapshotNews") {
            try? fileManager.copyItem(at: URL(fileURLWithPath: news), to: scratch.appendingPathComponent(NewsCache.fileName))
        }

        let suite = "TokenroomSnapshots-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return true }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let disconnected: [Provider] = [.devin, .antigravity]
        for provider in Provider.allCases {
            settings.setEnabled(provider, samples.contains { $0.provider == provider } || disconnected.contains(provider))
        }
        settings.newsEnabled = true
        settings.showsAlertsOnMac = true
        settings.setBudget(1000, for: .anthropicOrg)
        let news = NewsStore(defaults: defaults, directory: scratch, now: now.addingTimeInterval(-2 * 86_400),
                             fetch: { .init(cache: $0.cache, newModels: []) }, notify: { _, _, _ in })
        if UserDefaults.standard.string(forKey: "TokenroomSnapshotNews") != nil {
            news.followedVoices = Set(NewsVoice.catalog.filter { $0.feed.map { news.cache.items[$0.id] != nil } ?? false }.map(\.id))
            news.followedStatusSources = Set(NewsStatusSource.catalog.filter { news.cache.items[$0.id] != nil }.map(\.id))
        }
        let store = QuotaStore(settings: settings, clients: [], cache: SnapshotCache(directory: scratch), relay: nil, news: news)
        for snapshot in samples {
            store.statuses[snapshot.provider] = .live(snapshot)
            store.checkedAt[snapshot.provider] = now.addingTimeInterval(-120)
        }
        for provider in disconnected {
            store.statuses[provider] = .signedOut(provider.signInHint)
        }
        store.lastAttempt = now.addingTimeInterval(-60)

        let bot = try! QuotaSnapshot.headlined(by: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 12,
            resetsAt: now.addingTimeInterval(3 * 86_400), windowSeconds: 7 * 86_400)], provider: .grokBot, fetchedAt: now)
        store.statuses[.grokBot] = .live(bot)
        store.checkedAt[.grokBot] = now
        let allEnabled = settings.enabled
        for style in PopoverStyle.allCases {
            settings.popoverStyle = style
            settings.enabled = [.openai, .claude, .grok, .grokBot]
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let suffix = appearance == .aqua ? "" : "-dark"
                render(PopoverView(store: store, onSettings: { _ in }), width: style.width, appearance: appearance,
                       to: output.appendingPathComponent("popover-\(style.rawValue)\(suffix).png"))
                render(PopoverView(store: store, onSettings: { _ in }, expanded: [.openai]), width: style.width, appearance: appearance,
                       to: output.appendingPathComponent("popover-\(style.rawValue)-detail\(suffix).png"))
            }
        }
        settings.popoverStyle = .orbit
        settings.enabled = [.openai, .claude, .grok, .grokBot, .cursor]
        settings.sharedXSource = .grok
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "" : "-dark"
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.orbit.width, appearance: appearance,
                   to: output.appendingPathComponent("popover-x-subscription\(suffix).png"))
        }
        settings.sharedXSource = nil
        settings.enabled = allEnabled
        render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.orbit.width, appearance: .aqua,
               to: output.appendingPathComponent("popover-orbit-many.png"))
        render(PopoverView(store: store, onSettings: { _ in }, expanded: [.deepseek]), width: PopoverStyle.orbit.width, appearance: .aqua,
               to: output.appendingPathComponent("popover-orbit-balance.png"))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "" : "-dark"
            for sample in UsageBreakdownSamples.all {
                render(VStack(alignment: .leading, spacing: 14) { UsageBreakdown(provider: sample.provider, date: sample.date) }.padding(20),
                       width: PopoverStyle.orbit.width, appearance: appearance, to: output.appendingPathComponent("breakdown-\(sample.name)\(suffix).png"))
            }
            for provider in [Provider.anthropicOrg, .copilot, .openrouter, .claude] {
                render(PopoverView(store: store, onSettings: { _ in }, expanded: [provider]), width: PopoverStyle.orbit.width, appearance: appearance,
                       to: output.appendingPathComponent("breakdown-in-\(provider.rawValue)\(suffix).png"))
            }
        }
        if let openai = store.statuses[.openai]?.snapshot {
            settings.enabled = [.openai, .claude, .grok, .grokBot]
            store.statuses[.openai] = .rateLimited(until: now.addingTimeInterval(600), cached: openai)
            render(PopoverView(store: store, onSettings: { _ in }, expanded: [.openai]), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-stale.png"))
            store.statuses[.openai] = .live(resetFixture(openai, now: now, everyWindow: true))
            renderResetBar(store, to: output.appendingPathComponent("menubar-meters-reset.png"))
            store.statuses[.openai] = .live(resetFixture(openai, now: now, everyWindow: false))
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-reset.png"))
            render(PopoverView(store: store, onSettings: { _ in }, expanded: [.openai]), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-reset-detail.png"))
            settings.popoverStyle = .instrument
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.instrument.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-instrument-reset.png"))
            settings.popoverStyle = .classic
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.classic.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-classic-reset.png"))
            settings.popoverStyle = .orbit
            renderResetBar(store, to: output.appendingPathComponent("menubar-meters-reset-fallback.png"))
            var secondaryReset = openai
            secondaryReset.windows[1].resetsAt = now.addingTimeInterval(-1)
            store.statuses[.openai] = .live(secondaryReset)
            render(PopoverView(store: store, onSettings: { _ in }, expanded: [.openai]), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-secondary-reset.png"))
            settings.popoverStyle = .classic
            render(PopoverView(store: store, onSettings: { _ in }, expanded: [.openai]), width: PopoverStyle.classic.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-classic-secondary-reset.png"))
            settings.popoverStyle = .orbit
            var nearly = openai
            nearly.usedPercent = 97
            nearly.windows[0].usedPercent = 97
            store.statuses[.openai] = .live(nearly)
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-critical.png"))
            settings.popoverStyle = .classic
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.classic.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-classic-critical.png"))
            settings.popoverStyle = .orbit
            var limited = openai
            limited.windows[1].usedPercent = 100
            store.statuses[.openai] = .live(limited)
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-secondary-limit.png"))
            store.statuses[.openai] = .live(openai)
            store.statuses[.openai] = .expired("Session expired. Run codex login to reconnect.", cached: openai)
            render(PopoverView(store: store, onSettings: { _ in }), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-expired.png"))
            store.statuses[.openai] = .live(openai)
        }
        renderPopoverStates(store, settings: settings, now: now, to: output)
        settings.enabled = [.openai, .claude, .grok, .grokBot]
        settings.popoverStyle = .orbit
        if UserDefaults.standard.bool(forKey: "TokenroomPopoverPreview") {
            settings.newsEnabled = false
            previewStatusItem = StatusItemController(store: store, onSettings: { _ in }, onNews: { _ in })
            previewStatusItem?.showPopover()
            return true
        }
        if UserDefaults.standard.bool(forKey: "TokenroomPopoverSnapshotsOnly") { return true }
        settings.enabled = allEnabled
        settings.popoverStyle = .classic

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "" : "-dark"
            render(PopoverView(store: store, onSettings: { _ in }), width: TokenroomTokens.popoverWidth, appearance: appearance, to: output.appendingPathComponent("popover\(suffix).png"))
            render(PopoverView(store: store, onSettings: { _ in }, expanded: [.openai, .deepseek]), width: TokenroomTokens.popoverWidth, appearance: appearance, to: output.appendingPathComponent("popover-expanded\(suffix).png"))
        }
        let relay = RelayPublisher(defaults: defaults, cloud: SnapshotCloud())
        let relayStore = QuotaStore(settings: settings, clients: [], cache: SnapshotCache(directory: scratch), relay: relay, news: news)
        Task { await relay.publish(store.relayEnvelope(at: now), force: true, now: now.addingTimeInterval(-120)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        for tab in SettingsTab.allCases {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let request = SettingsTabRequest()
                request.tab = tab
                renderWindow(SettingsView(store: tab == .iPhone ? relayStore : store, request: request), size: NSSize(width: 820, height: 620), appearance: appearance,
                             title: SettingsPage.page(for: tab).title, showsTitle: false,
                             to: output.appendingPathComponent("settings-\(tab.rawValue)\(appearance == .aqua ? "" : "-dark").png"))
            }
        }
        for (tab, height) in [(SettingsTab.providers, 1500.0), (.keys, 1500), (.menuBar, 1100)] {
            let request = SettingsTabRequest()
            request.tab = tab
            renderWindow(SettingsView(store: store, request: request), size: NSSize(width: 820, height: height),
                         title: SettingsPage.page(for: tab).title, showsTitle: false, to: output.appendingPathComponent("settings-\(tab.rawValue)-full.png"))
        }
        for (query, tab) in [("status line", SettingsTab.providers), ("DeepSeek", .keys)] {
            let request = SettingsTabRequest()
            request.tab = tab
            renderWindow(SettingsView(store: store, request: request, search: query), size: NSSize(width: 820, height: 620),
                         title: SettingsPage.page(for: tab).title, showsTitle: false, to: output.appendingPathComponent("settings-search-\(tab.rawValue).png"))
        }
        render(AddKeySheet(provider: .openrouter, keys: CredentialReaders.apiKeys) {}, width: 420, appearance: .aqua,
               to: output.appendingPathComponent("settings-add-key.png"))
        let unavailable = SettingsTabRequest()
        unavailable.tab = .iPhone
        let localStore = QuotaStore(settings: settings, clients: [], cache: SnapshotCache(directory: scratch),
                                    relay: RelayPublisher(defaults: defaults, cloud: nil), news: news)
        renderWindow(SettingsView(store: localStore, request: unavailable), size: NSSize(width: 820, height: 620),
                     title: SettingsPage.page(for: .iPhone).title, showsTitle: false, to: output.appendingPathComponent("settings-iPhone-unavailable.png"))
        let newsPages: [(page: NewsPage, name: String, title: String)] = [
            (.destination(.today), "news", "Today"), (.destination(.following), "news-following", "Following"),
            (.destination(.skills), "news-skills", "Skills"), (.destination(.saved), "news-saved", "Saved"),
            (.filter(.models), "news-models", "Models"), (.filter(.announcements), "news-announcements", "Announcements"),
            (.filter(.retiring), "news-retiring", "Retirements"),
        ]
        for entry in newsPages {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                renderWindow(NewsWindowView(store: store, onOpenSettings: {}, page: entry.page), size: NSSize(width: 1160, height: 800), appearance: appearance,
                             title: entry.title, showsTitle: true, to: output.appendingPathComponent("\(entry.name)\(appearance == .aqua ? "" : "-dark").png"))
            }
        }
        if let item = news.allAnnouncements.first {
            render(NewsStoryDetail(item: item, library: NewsLibrary(directory: nil)), width: 720, height: 660, appearance: .aqua, to: output.appendingPathComponent("news-story-detail.png"))
            render(NewsStoryDetail(item: item, library: NewsLibrary(directory: nil)), width: 720, height: 660, appearance: .darkAqua, to: output.appendingPathComponent("news-story-detail-dark.png"))
        }
        renderNewsEdgeStates(store: store, now: now, output: output)

        render(ProviderIconSheet(), width: 620, appearance: .aqua, to: output.appendingPathComponent("provider-icons.png"))
        render(ProviderIconSheet(), width: 620, appearance: .darkAqua, to: output.appendingPathComponent("provider-icons-dark.png"))

        let allGlyphMeters = Provider.allCases.enumerated().map { index, provider in
            MenuMeter(
                provider: provider,
                valueText: "\(min(95, (index + 1) * 5))",
                usedPercent: Double(min(95, (index + 1) * 5)),
                isStale: false,
                isPlaceholder: false
            )
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "" : "-dark"
            let allBar = MenuBarLabel(meters: allGlyphMeters, style: .meters)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(appearance == .aqua ? Color(white: 0.93) : Color(white: 0.16))
            render(allBar, width: nil, height: 24, appearance: appearance, to: output.appendingPathComponent("menubar-all-glyphs\(suffix).png"))
        }

        let meters = store.menuMeters.filter { [.claude, .openai, .cursor, .copilot].contains($0.provider) }
        for style in MenuBarStyle.allCases {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let suffix = appearance == .aqua ? "" : "-dark"
                let bar = MenuBarLabel(meters: meters, style: style)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(appearance == .aqua ? Color(white: 0.93) : Color(white: 0.16))
                render(bar, width: nil, height: 24, appearance: appearance, to: output.appendingPathComponent("menubar-\(style.rawValue)\(suffix).png"))
            }
        }
        return true
    }

    private static func renderNewsEdgeStates(store: QuotaStore, now: Date, output: URL) {
        let primarySkill = SkillListing(
            owner: "tinker", slug: "pr-review", name: "PR review",
            summary: "Reads a pull request the way a careful teammate would and flags risky changes.",
            version: "1.4.0", updatedAt: now.addingTimeInterval(-5 * 86_400),
            downloads: 12_180, stars: 124, requirements: ["bins: git", "env: GITHUB_TOKEN"],
            sourceRank: 3, installs: 870, categories: ["development"]
        )
        let similarSkill = SkillListing(
            owner: "northwind", slug: "pr-review-pro", name: "PR review pro",
            summary: "Reads a pull request and highlights missing test coverage.",
            version: "1.1.0", updatedAt: now.addingTimeInterval(-10 * 86_400),
            downloads: 4_480, stars: 45, requirements: [], sourceRank: 8, installs: 320, categories: ["development"]
        )
        let skillPick = CuratedSkill(listing: primarySkill, category: .coding, reasons: [.widelyUsed, .field(.coding)], similar: [similarSkill])
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "" : "-dark"
            render(NavigationStack { SkillListingDetail(item: primarySkill, shelf: .curated, pick: skillPick, checkedAt: now.addingTimeInterval(-120), library: NewsLibrary(directory: nil)) },
                   width: 720, height: 920, appearance: appearance, to: output.appendingPathComponent("news-skill-detail\(suffix).png"))
        }

        let patchLead = FeedItem(
            id: "codex-2-14-3", title: "2.14.3", link: URL(string: "https://example.com/codex/2.14.3"),
            published: now.addingTimeInterval(-3 * 3600), source: "Codex", sourceID: "codex-releases",
            kind: .officialAnnouncement, publisherPublishedAt: now.addingTimeInterval(-3 * 3600),
            excerpt: "Fixes diff scrolling in wide terminals and preserves cursor selection on refresh."
        )
        let patch2 = FeedItem(
            id: "codex-2-14-2", title: "2.14.2", link: URL(string: "https://example.com/codex/2.14.2"),
            published: now.addingTimeInterval(-7 * 3600), source: "Codex", sourceID: "codex-releases",
            kind: .officialAnnouncement, publisherPublishedAt: now.addingTimeInterval(-7 * 3600),
            excerpt: "Fixes patch apply errors on renamed files."
        )
        let patch1 = FeedItem(
            id: "codex-2-14-1", title: "2.14.1", link: URL(string: "https://example.com/codex/2.14.1"),
            published: now.addingTimeInterval(-11 * 3600), source: "Codex", sourceID: "codex-releases",
            kind: .officialAnnouncement, publisherPublishedAt: now.addingTimeInterval(-11 * 3600),
            excerpt: "Fixes session resume after network changes."
        )
        let patchCluster = NewsStoryCluster(lead: patchLead, members: [patchLead, patch2, patch1],
                                            shape: .patchRun(oldestVersion: "2.14.1", newestVersion: "2.14.3"),
                                            distinctSourceFamilies: 1, displayTitle: "Codex 2.14.1–2.14.3 (3 patches)")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "" : "-dark"
            render(NewsStoryDetail(item: patchLead, library: NewsLibrary(directory: nil), cluster: patchCluster, reason: "3 patches folded · Connected tool"),
                   width: 720, height: 760, appearance: appearance, to: output.appendingPathComponent("news-story-cluster\(suffix).png"))
        }

        if let model = store.news?.models().first {
            render(NewsModelDetail(model: model, library: NewsLibrary(directory: nil)),
                   width: 720, height: 540, appearance: .aqua, to: output.appendingPathComponent("news-model-detail.png"))
        }

        let savedLib = NewsLibrary(directory: nil)
        if let firstStory = store.news?.allAnnouncements.first { _ = savedLib.save(firstStory.bookmark(now: now.addingTimeInterval(-600))) }
        if let firstModel = store.news?.models().first { _ = savedLib.save(firstModel.bookmark(now: now.addingTimeInterval(-1200))) }
        _ = savedLib.save(primarySkill.bookmark(shelf: .curated, checkedAt: now.addingTimeInterval(-120), now: now.addingTimeInterval(-1800)))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "" : "-dark"
            render(NavigationStack { ScrollView { MacNewsSavedList(library: savedLib).padding(24) } },
                   width: 860, height: 420, appearance: appearance, to: output.appendingPathComponent("news-saved-populated\(suffix).png"))
        }

        guard let newsPath = UserDefaults.standard.string(forKey: "TokenroomSnapshotNews") else { return }
        let baseFolder = URL(fileURLWithPath: newsPath).deletingLastPathComponent()

        func renderTodayVariant(folderName: String, followNone: Bool, outputName: String, appearances: [NSAppearance.Name]) {
            let variantDir = baseFolder.appendingPathComponent(folderName)
            let variantCache = NewsCache.load(from: variantDir)
            let variantSuite = "TokenroomSnapshots-\(outputName)-\(UUID().uuidString)"
            guard let variantDefaults = UserDefaults(suiteName: variantSuite) else { return }
            defer { variantDefaults.removePersistentDomain(forName: variantSuite) }
            let variantSettings = AppSettings(defaults: variantDefaults)
            variantSettings.newsEnabled = true
            let variantNews = NewsStore(defaults: variantDefaults, directory: nil, now: now.addingTimeInterval(-2 * 86_400),
                                        initialCache: variantCache, fetch: { .init(cache: $0.cache, newModels: []) }, notify: { _, _, _ in })
            if followNone {
                variantNews.followedSources = []
                variantNews.followedVendors = []
                variantNews.followedVoices = []
                variantNews.followedStatusSources = []
            } else {
                variantNews.followedStatusSources = Set(NewsStatusSource.catalog.filter { variantCache.items[$0.id] != nil }.map(\.id))
            }
            let variantStore = QuotaStore(settings: variantSettings, clients: [], cache: SnapshotCache(directory: variantDir), relay: nil, news: variantNews)
            for appearance in appearances {
                let suffix = appearance == .aqua ? "" : "-dark"
                renderWindow(NewsWindowView(store: variantStore, onOpenSettings: {}, page: .destination(.today)),
                             size: NSSize(width: 1160, height: 800), appearance: appearance, title: "Today", showsTitle: true,
                             to: output.appendingPathComponent("\(outputName)\(suffix).png"))
            }
        }

        renderTodayVariant(folderName: "long-titles", followNone: false, outputName: "news-today-active-status", appearances: [.aqua, .darkAqua])
        renderTodayVariant(folderName: "one-story", followNone: false, outputName: "news-today-one-story", appearances: [.aqua])
        renderTodayVariant(folderName: "quiet", followNone: true, outputName: "news-today-nothing-followed", appearances: [.aqua])

        let failedSkills = SkillsStore(fetch: { _ in .status(503, retryAfter: nil) }, clock: { now })
        Task { await failedSkills.show(.curated) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        render(NavigationStack { ScrollView { MacNewsSkillsShelf(skills: failedSkills, library: NewsLibrary(directory: nil)).padding(24) } },
               width: 860, height: 460, appearance: .aqua, to: output.appendingPathComponent("news-skills-error.png"))

        let partialDir = baseFolder.appendingPathComponent("skills-partial")
        let downloadsData = try? Data(contentsOf: partialDir.appendingPathComponent("skills-downloads.json"))
        let partialSkills = SkillsStore(fetch: { request in
            if request.url?.query()?.contains("category=development") == true { return .status(429, retryAfter: "600") }
            return downloadsData.map { .body($0) } ?? .unreachable
        }, clock: { now })
        Task { await partialSkills.show(.curated) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        render(NavigationStack { ScrollView { MacNewsSkillsShelf(skills: partialSkills, library: NewsLibrary(directory: nil)).padding(24) } },
               width: 860, height: 540, appearance: .aqua, to: output.appendingPathComponent("news-skills-partial.png"))
    }

    private static func renderPopoverStates(_ store: QuotaStore, settings: AppSettings, now: Date, to output: URL) {
        let statuses = store.statuses
        let checked = store.checkedAt
        let enabled = settings.enabled
        defer {
            store.statuses = statuses
            store.checkedAt = checked
            settings.enabled = enabled
        }
        func shoot(_ name: String, order: PopoverOrder = PopoverOrder(), expanded: Set<Provider> = [], isDark: Bool = false) {
            let style = settings.popoverStyle
            render(PopoverView(store: store, order: order, onSettings: { _ in }, expanded: expanded), width: style.width, appearance: isDark ? .darkAqua : .aqua,
                   to: output.appendingPathComponent("popover-\(style.rawValue)-\(name)\(isDark ? "-dark" : "").png"))
        }
        func reading(_ provider: Provider, _ windows: [(String, WindowKind, String, Double, TimeInterval)]) -> QuotaSnapshot {
            try! QuotaSnapshot.headlined(by: windows.map { id, kind, title, used, reset in
                QuotaWindow(id: id, kind: kind, title: title, usedPercent: used, resetsAt: now.addingTimeInterval(reset),
                            windowSeconds: kind == .session ? 5 * 3600 : 7 * 86_400)
            }, provider: provider, fetchedAt: now.addingTimeInterval(-120))
        }
        let codex = statuses[.openai]?.snapshot
        let session: (String, WindowKind, String, Double, TimeInterval) = ("session", .session, "Session", 100, 2 * 3600)
        for style in PopoverStyle.allCases {
            settings.popoverStyle = style
            settings.enabled = []
            shoot("empty")
            settings.enabled = [.claude]
            shoot("one")
            shoot("one", isDark: true)

            settings.enabled = [.openai, .claude, .grok, .cursor, .copilot, .devin]
            store.statuses[.openai] = .expired("Session expired. Run codex login to reconnect.", cached: codex)
            store.statuses[.claude] = statuses[.grok]?.snapshot.map { _ in .live(reading(.claude, [("weekly", .weekly, "Weekly", 38, 2.2 * 86_400), session])) }
            store.statuses[.grok] = .loading
            store.statuses[.cursor] = .rateLimited(until: now.addingTimeInterval(600), cached: nil)
            store.statuses[.copilot] = statuses[.copilot]?.snapshot.map { .stale($0) }
            store.checkedAt[.copilot] = now.addingTimeInterval(-3 * 3600)
            shoot("states")
            shoot("states", isDark: true)
            shoot("expired-detail", expanded: [.openai])

            settings.enabled = [.openai, .claude, .cursor, .devin, .copilot]
            store.statuses[.openai] = .expired("Session expired. Run codex login to reconnect.", cached: nil)
            store.statuses[.claude] = .signedOut(Provider.claude.signInHint)
            store.statuses[.cursor] = .unreachable(cached: nil)
            store.statuses[.copilot] = .notEntitled("This GitHub account has no Copilot plan.")
            shoot("signed-out")
            store.signIn.phase = .running(.claude)
            shoot("signing-in")
            store.signIn.phase = .needsInstall(.claude, tool: "claude", url: Provider.claude.installURL)
            shoot("needs-install")
            store.signIn.phase = .idle

            settings.enabled = [.openai, .claude, .cursor]
            store.statuses[.openai] = .unreadable(cached: codex)
            store.statuses[.claude] = statuses[.claude]
            store.statuses[.cursor] = .unreadable(cached: nil)
            shoot("unreadable")

            settings.enabled = Set(Provider.allCases)
            for (index, provider) in Provider.allCases.enumerated() {
                var windows: [(String, WindowKind, String, Double, TimeInterval)] = [("weekly", .weekly, "Weekly", Double((index * 37) % 101), Double(index % 6 + 1) * 86_400 + 5000)]
                if index.isMultiple(of: 3) { windows.append(("session", .session, "Session", Double((index * 23) % 90), 9000)) }
                if index == 2 { windows.append(("limit-0", .weekly, "Claude Sonnet and Haiku weekly allowance", 55, 9 * 86_400)) }
                store.statuses[provider] = .live(reading(provider, windows))
                store.checkedAt[provider] = now
            }
            shoot("all")
            shoot("all", isDark: true)

            settings.enabled = Set(Provider.allCases.prefix(10))
            for (index, provider) in Provider.allCases.prefix(10).enumerated() {
                let used = index < 7 ? [84, 96, 100, 88, 91, 82, 93][index] : Double(index * 6 - 30)
                store.statuses[provider] = .live(reading(provider, [("weekly", .weekly, "Weekly", used, Double(index % 5 + 1) * 86_400 + 5000)]))
            }
            shoot("urgent")
            shoot("urgent", isDark: true)
            let unfolded = PopoverOrder()
            unfolded.showsAllUrgent = true
            shoot("urgent-unfolded", order: unfolded)

            settings.enabled = [.openai, .claude, .grok, .cursor]
            for (provider, used) in [(Provider.openai, 92.0), (.claude, 34), (.grok, 61), (.cursor, 12)] {
                store.statuses[provider] = .live(reading(provider, [("weekly", .weekly, "Weekly", used, 2 * 86_400 + 5000)]))
            }
            let open = PopoverOrder()
            open.opened(store)
            store.statuses[.claude] = .live(reading(.claude, [("weekly", .weekly, "Weekly", 100, 2 * 86_400 + 5000)]))
            shoot("reached-while-open", order: open)
            store.statuses = statuses
            store.checkedAt = checked
            settings.enabled = [.anthropicOrg, .copilot, .openrouter, .claude]
            for provider in [Provider.anthropicOrg, .copilot, .claude] {
                shoot("breakdown-\(provider.rawValue)", expanded: [provider])
            }
        }
        settings.popoverStyle = .orbit

        settings.enabled = [.openai, .claude, .antigravity]
        let slow = QuotaStore(settings: settings, clients: [SlowClient(provider: .antigravity)],
                              cache: SnapshotCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)))
        for provider in [Provider.openai, .claude] {
            slow.statuses[provider] = statuses[provider]
            slow.checkedAt[provider] = checked[provider]
        }
        let refresh = Task { await slow.refresh(force: true) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        for (name, expanded) in [("checking", Set<Provider>()), ("checking-detail", [.openai])] {
            render(PopoverView(store: slow, onSettings: { _ in }, expanded: expanded), width: PopoverStyle.orbit.width, appearance: .aqua,
                   to: output.appendingPathComponent("popover-orbit-\(name).png"))
        }
        refresh.cancel()
        slow.stop()
    }

    private struct SlowClient: ProviderClient {
        let provider: Provider

        func fetch() async -> Result<QuotaSnapshot, ProviderError> {
            try? await Task.sleep(for: .seconds(60))
            return .failure(.unreachable)
        }
    }

    private struct SnapshotCloud: RelayCloud {
        func accountStatus() async throws -> CKAccountStatus { .available }
        func accountFingerprint() async throws -> String { "" }
        func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws {}
        func publishHistory(sourceID: String, history: RelayHistory) async throws {}
        func alertPreferences() async throws -> AlertPreferences? { nil }
        func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution {
            .init(preferences: local, needsPublish: false)
        }
        func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { false }
        func saveAlert(_ alert: UsageAlert) async throws -> Bool { false }
        func pruneEvents(now: Date) async throws {}
        func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws {}
        func resetZone() async {}
    }

    private struct ProviderIconSheet: View {
        var body: some View {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 10) {
                ForEach(Provider.allCases, id: \.self) { provider in
                    HStack(spacing: 8) {
                        ProviderMark(provider: provider, size: 36)
                        ProviderMark(provider: provider, size: 18)
                        ProviderGlyph(provider: provider, size: TokenroomTokens.menuIconSize)
                            .padding(.horizontal, 4)
                        Text(provider.displayName)
                            .font(.system(size: 13))
                    }
                }
            }
            .padding(16)
        }
    }

    static func resetFixture(_ snapshot: QuotaSnapshot, now: Date, everyWindow: Bool) -> QuotaSnapshot {
        var elapsed = snapshot
        let past = now.addingTimeInterval(-1)
        elapsed.resetsAt = past
        for index in elapsed.windows.indices where index == 0 || (everyWindow && elapsed.windows[index].isMetered) {
            elapsed.windows[index].resetsAt = past
        }
        return elapsed
    }

    private static func renderResetBar(_ store: QuotaStore, to url: URL) {
        let bar = MenuBarLabel(meters: store.menuMeters.filter { [.claude, .openai, .grok].contains($0.provider) }, style: .meters)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color(white: 0.93))
        render(bar, width: nil, height: 24, appearance: .aqua, to: url)
    }

    private static func renderWindow<Content: View>(_ view: Content, size: NSSize, appearance: NSAppearance.Name = .aqua, title: String = "Tokenroom", showsTitle: Bool = true, to url: URL) {
        let usual = NSApp.appearance
        NSApp.appearance = NSAppearance(named: appearance)
        defer { NSApp.appearance = usual }
        let hosting = NSHostingController(rootView: view.environment(\.controlActiveState, .key).environment(\.appearsActive, true))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = ActiveSnapshotWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.title = title
        window.titleVisibility = showsTitle ? .visible : .hidden
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        window.makeFirstResponder(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        if window.firstResponder is NSText {
            window.makeFirstResponder(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        if let image = composited(window) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        } else if let frame = window.contentView?.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        window.orderOut(nil)
    }

    private static func composited(_ window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        return capture(.null, 1 << 3, CGWindowID(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue()
    }

    private final class ActiveSnapshotWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc var hasKeyAppearance: Bool { true }
        @objc var hasMainAppearance: Bool { true }
    }

    private static func render<Content: View>(_ view: Content, width: CGFloat?, height: CGFloat? = nil, appearance: NSAppearance.Name, to url: URL) {
        let hosting = NSHostingView(rootView: view
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: appearance)
        let fitting = hosting.fittingSize
        let size = NSSize(width: width ?? fitting.width, height: height ?? fitting.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
