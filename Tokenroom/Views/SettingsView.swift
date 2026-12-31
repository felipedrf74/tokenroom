import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case general
    case providers
    case keys
    case alerts
    case news
    case menuBar
    case iPhone
}

@Observable
@MainActor
final class SettingsTabRequest {
    var tab: SettingsTab = .providers
    private(set) var count = 0

    func open(_ destination: SettingsTab?) {
        guard let destination else { return }
        tab = destination
        count += 1
    }
}

struct SettingsView: View {
    @Bindable var store: QuotaStore
    @Bindable var request: SettingsTabRequest
    var onNews: () -> Void = {}
    @State var search = ""
    @State private var keySheet: Provider?
    @State private var closedKeySheets = 0
    @FocusState private var sidebarFocused: Bool

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { request.tab }, set: { if let tab = $0 { request.tab = tab } })) {
                ForEach(SettingsPage.groups, id: \.title) { group in
                    let pages = group.pages.filter { $0.tab != .iPhone || store.relay != nil }.filter { $0.matches(search) }
                    if !pages.isEmpty {
                        Section(group.title) {
                            ForEach(pages) { page in
                                Label {
                                    Text(page.title)
                                } icon: {
                                    SettingsIcon(symbol: page.symbol, tint: page.tint)
                                }
                                .tag(page.tab)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .focused($sidebarFocused)
            .defaultFocus($sidebarFocused, true)
            .searchable(text: $search, placement: .sidebar, prompt: "Search settings")
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            let page = SettingsPage.page(for: request.tab)
            content(for: request.tab)
                .environment(\.settingsHeader, SettingsHeaderInfo(page: page, summary: summary(for: request.tab)))
        }
        .frame(minWidth: 760, idealWidth: 820, minHeight: 560)
        .navigationTitle(SettingsPage.page(for: request.tab).title)
        .onChange(of: store.pendingKeyProvider, initial: true) { _, provider in
            guard let provider else { return }
            keySheet = provider
            store.pendingKeyProvider = nil
        }
        .sheet(item: $keySheet, onDismiss: { closedKeySheets += 1 }) { provider in
            AddKeySheet(provider: provider, keys: CredentialReaders.apiKeys) { validation in
                store.settings.setEnabled(provider, true)
                Task { await store.credentialsChanged(for: provider, validation: validation) }
            }
        }
        .onChange(of: request.count) { search = "" }
        .onChange(of: search) { _, text in
            if !SettingsPage.page(for: request.tab).matches(text),
               let first = SettingsPage.groups.flatMap(\.pages).first(where: { $0.matches(text) && ($0.tab != .iPhone || store.relay != nil) }) {
                request.tab = first.tab
            }
        }
    }

    @ViewBuilder
    private func content(for tab: SettingsTab) -> some View {
        switch tab {
        case .general: GeneralSettings(store: store)
        case .providers:
            ProvidersSettings(store: store, search: search) { keySheet = $0 }
        case .keys: KeysSettings(store: store, search: search, closedSheets: closedKeySheets) { keySheet = $0 }
        case .alerts: AlertsSettings(store: store)
        case .news: NewsSettings(store: store, search: search, onNews: onNews)
        case .menuBar: MenuBarSettings(store: store)
        case .iPhone:
            Form {
                SettingsHeaderSection()
                if let relay = store.relay {
                    RelaySettingsSection(relay: relay)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func summary(for tab: SettingsTab) -> String? {
        switch tab {
        case .providers:
            let personal = Provider.allCases.filter { $0.category != .orgSpend }
            return "\(personal.filter { store.settings.isEnabled($0) }.count) of \(personal.count) on"
        case .news, .menuBar:
            return nil
        case .iPhone:
            guard let relay = store.relay else { return nil }
            switch relay.state {
            case .unavailable: return "Unavailable"
            case .off: return "Off"
            case .waiting: return "Waiting for readings"
            case .noAccount: return "Sign in to iCloud"
            case .sent: return nil
            case .failed: return "Couldn't sync"
            case .paused: return "Paused"
            }
        case .alerts:
            switch (store.settings.showsAlertsOnMac, store.sendsAlertsToiCloud) {
            case (true, true): return "On this Mac and iPhone"
            case (false, true): return "On iPhone"
            case (true, false): return "On this Mac"
            case (false, false): return "Off on this Mac"
            }
        case .general, .keys:
            return nil
        }
    }
}

struct SettingsPage: Identifiable {
    var tab: SettingsTab
    var title: String
    var symbol: String
    var tint: Color
    var text: String
    var keywords: [String] = []

    var id: SettingsTab { tab }

    func matches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return ([title, text] + keywords).contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static let groups: [(title: String, pages: [SettingsPage])] = [
        ("Essentials", [
            SettingsPage(tab: .general, title: "General", symbol: "gearshape.fill", tint: .gray,
                         text: "Start with your Mac, and about Tokenroom.", keywords: ["launch", "login", "version", "privacy", "headroom"]),
            SettingsPage(tab: .menuBar, title: "Menu Bar", symbol: "menubar.rectangle", tint: .blue,
                         text: "How usage looks in the menu bar, how often it's checked, and which providers show there.", keywords: ["meters", "percents", "refresh", "style"]),
        ]),
        ("Usage", [
            SettingsPage(tab: .providers, title: "Providers", symbol: "square.stack.3d.up.fill", tint: .indigo,
                         text: "The plans and tools Tokenroom reads, with the logins already on this Mac.",
                         keywords: Provider.allCases.map(\.displayName) + SettingsSearch.bridgeWords + SettingsSearch.sharedWords + ["sign in", "enable"]),
            SettingsPage(tab: .keys, title: "API Keys", symbol: "key.fill", tint: .gray,
                         text: "Coding plans, balances, and organization spend, read with keys that stay in this Mac's Keychain.",
                         keywords: Provider.allCases.filter(\.readsWithKey).map(\.displayName) + ["token", "budget", "reference"]),
            SettingsPage(tab: .alerts, title: "Alerts", symbol: "bell.badge.fill", tint: .red,
                         text: "When to hear about a limit, a reset, or a balance.", keywords: ["notifications", "quiet hours", "threshold"]),
        ]),
        ("More", [
            SettingsPage(tab: .news, title: "News", symbol: "newspaper.fill", tint: .pink,
                         text: "New models and official announcements from the labs and tools you follow.", keywords: ["models", "labs", "feeds", "changelog"] + FeedSource.toggles.map(\.name) + ModelFeed.vendorNames.values.sorted()),
            SettingsPage(tab: .iPhone, title: "iPhone & Watch", symbol: "iphone.gen3", tint: .green,
                         text: "Readings for Tokenroom on your iPhone and Apple Watch, through your iCloud.", keywords: ["icloud", "sync", "watch", "relay"]),
        ]),
    ]

    static func page(for tab: SettingsTab) -> SettingsPage {
        groups.flatMap(\.pages).first { $0.tab == tab } ?? groups[0].pages[0]
    }
}

enum SettingsSearch {
    static let bridgeWords = ["status line", "statusline", "status-line bridge"]
    static let sharedWords = [XSubscription.name, "shared X usage"]

    static func findsBridge(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.count > 2 && bridgeWords.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static func providers(_ providers: [Provider], query: String) -> [Provider] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return providers }
        let found = providers.filter { provider in
            ([provider.displayName] + (provider == .claude ? bridgeWords : []) + (XSubscription.connections.contains(provider) ? sharedWords : []))
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return found.isEmpty ? providers : found
    }

    static func news(_ labs: [(id: String, name: String)], query: String) -> NewsFollowingResults {
        let found = NewsFollowingResults(vendorChoices: labs, query: query)
        return found.hasMatches(in: .tools) ? found : NewsFollowingResults(vendorChoices: labs)
    }
}

struct SettingsIcon: View {
    var symbol: String
    var tint: Color
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(tint.gradient))
            .accessibilityHidden(true)
    }
}

private struct SettingsPageHeader: View {
    var page: SettingsPage
    var summary: String?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            SettingsIcon(symbol: page.symbol, tint: page.tint, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title)
                    .font(.system(size: 15, weight: .semibold))
                Text(page.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let summary {
                SettingsTag(text: summary)
            }
        }
    }
}

struct SettingsHeaderInfo {
    var page: SettingsPage
    var summary: String?
}

private struct SettingsHeaderKey: EnvironmentKey {
    static let defaultValue: SettingsHeaderInfo? = nil
}

extension EnvironmentValues {
    var settingsHeader: SettingsHeaderInfo? {
        get { self[SettingsHeaderKey.self] }
        set { self[SettingsHeaderKey.self] = newValue }
    }
}

struct SettingsHeaderSection: View {
    @Environment(\.settingsHeader) private var header

    var body: some View {
        if let header {
            Section {
                EmptyView()
            } header: {
                SettingsPageHeader(page: header.page, summary: header.summary)
                    .padding(.horizontal, -10)
                    .padding(.bottom, 4)
            }
        }
    }
}

struct SettingsSectionTitle: View {
    var text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.top, 10)
    }
}

struct SettingsTag: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .fixedSize()
    }
}

private struct SettingsDetails: View {
    var title: String
    var text: String

    var body: some View {
        DisclosureGroup(title) {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct GeneralSettings: View {
    @Bindable var store: QuotaStore

    var body: some View {
        Form {
            SettingsHeaderSection()
            Section {
                Toggle("Launch at login", isOn: $store.settings.launchAtLogin)
            }
            if let legacy = LegacyMigration.legacyAppURL {
                Section {
                    Text("Headroom is still on this Mac. Quit it, remove it from Login Items in System Settings › General, and move it to the Trash.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        if LegacyMigration.isLegacyAppRunning {
                            Button("Quit Headroom") { store.quitLegacyApp() }
                        }
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([legacy])
                        }
                    }
                } header: {
                    SettingsSectionTitle("Headroom")
                }
            }
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .frame(width: 40, height: 40)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tokenroom \(TokenroomIdentity.version)")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Usage stays on your devices and in your private iCloud. Logins and keys never leave this Mac.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
                Link("Privacy", destination: TokenroomIdentity.privacyURL)
                Link("Source code", destination: TokenroomIdentity.repositoryURL)
            } header: {
                SettingsSectionTitle("About")
            } footer: {
                Text("Tokenroom isn't affiliated with any of the providers it shows.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ProvidersSettings: View {
    @Bindable var store: QuotaStore
    var search = ""
    var onAddKey: (Provider) -> Void
    @State private var detected: Set<Provider> = []

    private static let unofficialNote = "Tools you sign in to are read from the same endpoints their own apps use: unofficial, and they can change without notice."

    var body: some View {
        Form {
            SettingsHeaderSection()
            let found = SettingsSearch.providers(Provider.allCases, query: search)
            if XSubscription.connections.contains(where: found.contains) {
                XSubscriptionPicker(choice: Binding(get: { .init(source: store.settings.sharedXSource) },
                                                    set: { store.settings.sharedXSource = $0.source }), available: XSubscription.connections.filter(store.settings.isEnabled),
                                    hasWeeklyReading: store.activeSharedXSource != nil)
                    .onChange(of: store.settings.sharedXSource) { Task { await store.share() } }
            }
            let personal = found.filter { $0.category != .orgSpend }
            let connected = personal.filter { store.settings.isEnabled($0) }
            let detectedOff = personal.filter { !store.settings.isEnabled($0) && detected.contains($0) }
            let available = personal.filter { !store.settings.isEnabled($0) && !detected.contains($0) }
            let orgSpend = found.filter { $0.category == .orgSpend }
            let unofficialSection = [connected, detectedOff, available].first { $0.contains(where: \.isUnofficial) }

            if !connected.isEmpty {
                Section {
                    ForEach(connected) { providerRow($0) }
                    SettingsDetails(title: "How sign-ins work", text: "Claude, Grok Build, and Codex access tokens expire after a few hours; Tokenroom renews them in that tool's own login, so you stay signed in. It doesn't keep a copy of the token. Names and emails are never stored or sent anywhere.")
                } header: {
                    SettingsSectionTitle("Enabled")
                } footer: {
                    Text(footnote("Tokenroom uses the login you already have.", unofficial: connected == unofficialSection))
                }
            }
            if !detectedOff.isEmpty {
                Section {
                    ForEach(detectedOff) { providerRow($0) }
                } header: {
                    SettingsSectionTitle("Detected on this Mac")
                } footer: {
                    Text(footnote("Signed in or set up on this Mac. Turn one on to see its usage.", unofficial: detectedOff == unofficialSection))
                }
            }
            if !available.isEmpty {
                Section {
                    ForEach(available) { providerRow($0) }
                } header: {
                    SettingsSectionTitle("Available")
                } footer: {
                    if available == unofficialSection {
                        Text(Self.unofficialNote)
                    }
                }
            }
            if !orgSpend.isEmpty {
                Section {
                    ForEach(orgSpend) { providerRow($0) }
                } header: {
                    SettingsSectionTitle("Organization billing")
                } footer: {
                    Text("Month-to-date spend with an admin or management key. These never turn on by themselves; use a dedicated key you can revoke.")
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if LaunchEnvironment.isUnitTestHost { return }
            #if DEBUG
            if UserDefaults.standard.string(forKey: "TokenroomSnapshots") != nil { return }
            #endif
            detected = await BlockingIO.run {
                Set(Provider.allCases.filter { CredentialReaders.hasSession($0) })
            }
        }
    }

    private func footnote(_ text: String, unofficial: Bool) -> String {
        unofficial ? "\(text) \(Self.unofficialNote)" : text
    }

    private func providerRow(_ provider: Provider) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                providerLabel(provider)
                Spacer(minLength: 8)
                rowActions(provider)
                providerToggle(provider)
            }
            if provider == .claude {
                ClaudeBridgeRow(isSearched: SettingsSearch.findsBridge(search))
                    .padding(.leading, 28)
            }
        }
        .padding(.vertical, 2)
    }

    private func needsKey(_ provider: Provider) -> Bool {
        guard store.settings.isEnabled(provider) else { return false }
        if case .signedOut = store.statuses[provider] ?? .loading { return true }
        return false
    }

    private func expiredKey(_ provider: Provider) -> Bool {
        guard store.settings.isEnabled(provider) else { return false }
        if case .expired = store.statuses[provider] ?? .loading { return true }
        return false
    }

    private func providerLabel(_ provider: Provider) -> some View {
        HStack(spacing: 8) {
            ProviderMark(provider: provider, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(provider.displayName)
                Text(caption(provider))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(provider.isUnofficial ? "Unofficial: read from the same endpoint \(provider.toolName) uses. It can change without notice." : "")
        .accessibilityHidden(true)
    }

    private func providerToggle(_ provider: Provider) -> some View {
        Toggle(isOn: Binding(
            get: { store.settings.isEnabled(provider) },
            set: { store.setEnabled(provider, $0) }
        )) {
            Text(provider.displayName)
        }
        .labelsHidden()
        .toggleStyle(.switch)
        .accessibilityLabel("\(provider.displayName), \(caption(provider))\(provider.isUnofficial ? ", unofficial source" : "")")
    }

    private func connection(_ provider: Provider) -> String? {
        switch provider.access {
        case .localLogin: provider.descriptor.fallbackKey == nil ? nil : "Login or token"
        case .codingPlanKey: "Key"
        case .pastedKey: provider.category == .orgSpend ? "Admin key" : "Key"
        }
    }

    private func caption(_ provider: Provider) -> String {
        let account = accountCaption(provider)
        guard case .failed(let active, let message) = store.signIn.phase,
              active == provider, store.settings.isEnabled(provider),
              ProviderCard.showsSignInControls(for: store.statuses[provider] ?? .loading) else { return account }
        return "\(account)\n\(message)"
    }

    private func accountCaption(_ provider: Provider) -> String {
        let connection = connection(provider)
        if store.settings.isEnabled(provider) {
            if let hint = store.signIn.phase.editorHint(for: provider, status: store.statuses[provider] ?? .loading) {
                return hint
            }
            return [store.accountCaption(provider), connection].compactMap(\.self).joined(separator: " · ")
        }
        if detected.contains(provider) {
            return provider.usesAPIKey ? "Key found on this Mac" : "Signed in on this Mac"
        }
        if provider.usesAPIKey {
            return provider.category == .orgSpend ? "Needs an admin key" : "Needs an API key"
        }
        return ["Sign in with \(provider.installToolName)", connection].compactMap(\.self).joined(separator: " · ")
    }

    @ViewBuilder
    private func rowActions(_ provider: Provider) -> some View {
        if provider.usesAPIKey {
            if needsKey(provider) || expiredKey(provider) {
                let verb = needsKey(provider) ? "Add" : "Replace"
                Button("\(verb) Key…") { onAddKey(provider) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("\(verb) \(provider.displayName) key")
            }
        } else {
            signInActions(provider)
        }
    }

    @ViewBuilder
    private func signInActions(_ provider: Provider) -> some View {
        let status = store.statuses[provider] ?? .loading
        let needsSignIn = store.settings.isEnabled(provider) && ProviderCard.showsSignInControls(for: status)
        if store.signIn.isWorking(provider) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for \(provider.installToolName)…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("Cancel") {
                    store.signIn.cancel()
                }
                .buttonStyle(.plain)
            }
        } else if case .needsInstall(let active, let tool, _) = store.signIn.phase, active == provider {
            HStack(spacing: 8) {
                Button("Install \(tool)") {
                    store.signIn.openInstallPage(provider)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Try Again") {
                    store.signIn.signIn(provider)
                }
                .buttonStyle(.plain)
            }
        } else if needsSignIn {
            Button(provider.signInTitle) {
                store.signIn.signIn(provider)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(store.signIn.phase.editorHint(for: provider, status: status) ?? provider.signInHint)
            .accessibilityLabel("\(provider.signInTitle), \(provider.displayName)")
        }
    }
}

private struct AlertsSettings: View {
    @Bindable var store: QuotaStore
    @State private var denied = false

    private var preferences: AlertPreferences {
        store.settings.alertPreferences
    }

    private var iPhoneNote: String {
        if store.sendsAlertsToiCloud {
            return "Your iPhone gets these through iCloud either way, once each, whichever device sees them first."
        }
        if store.relay?.isAvailable == true {
            return "Your iPhone gets these only while Send readings to iCloud is on, in iPhone & Watch."
        }
        return "This copy of Tokenroom can't use iCloud, so only this Mac can show these."
    }

    var body: some View {
        Form {
            SettingsHeaderSection()
            Section {
                Toggle("Show alerts on this Mac", isOn: Binding(
                    get: { store.settings.showsAlertsOnMac },
                    set: { isOn in
                        guard isOn else {
                            store.settings.showsAlertsOnMac = false
                            return
                        }
                        Task {
                            let allowed = await MacAlerts.requestPermission()
                            store.settings.showsAlertsOnMac = allowed
                            denied = !allowed
                        }
                    }
                ))
            } footer: {
                Text(denied
                    ? "Notifications are off for Tokenroom. Turn them on in System Settings › Notifications."
                    : iPhoneNote)
            }

            Section {
                ForEach(AlertPreferences.supportedThresholds, id: \.self) { level in
                    Toggle("\(level)% used", isOn: levelBinding(level, \.sessionThresholds))
                }
                Toggle("Before it runs out", isOn: binding(get: \.sessionRunsOut, set: { $0.sessionRunsOut = $1 }))
            } header: {
                SettingsSectionTitle("5-hour limits")
            } footer: {
                Text("\"Before it runs out\" alerts when the pace would use the limit up before it resets, once at least half is used.")
            }

            Section {
                ForEach(AlertPreferences.supportedThresholds, id: \.self) { level in
                    Toggle("\(level)% used", isOn: levelBinding(level, \.thresholds))
                }
                Toggle("Before it runs out, at least a day early", isOn: binding(get: \.limitRunsOut, set: { $0.limitRunsOut = $1 }))
            } header: {
                SettingsSectionTitle("Weekly and monthly limits")
            }

            Section {
                Toggle("A busy window resets", isOn: binding(get: \.resets, set: { $0.resets = $1 }))
                Toggle("Banked resets arrive or are about to expire", isOn: binding(get: \.banked, set: { $0.banked = $1 }))
                Toggle("A balance or budget runs low", isOn: binding(get: \.lowBalance, set: { $0.lowBalance = $1 }))
                Toggle("New models from labs you follow", isOn: binding(get: \.newModels, set: { $0.newModels = $1 }))
            } header: {
                SettingsSectionTitle("Also alert me when")
            } footer: {
                Text("Shared with Tokenroom on your iPhone through iCloud; a change on either device applies to both. Low balance alerts need a reference or budget in API Keys.")
            }

            Section {
                Toggle("Quiet hours", isOn: binding(get: \.quietHours, set: { $0.quietHours = $1 }))
                if preferences.quietHours {
                    Picker("From", selection: binding(get: \.quietStartHour, set: { $0.quietStartHour = $1 })) {
                        ForEach(0..<24, id: \.self) { Text(Self.hourText($0)).tag($0) }
                    }
                    Picker("Until", selection: binding(get: \.quietEndHour, set: { $0.quietEndHour = $1 })) {
                        ForEach(0..<24, id: \.self) { Text(Self.hourText($0)).tag($0) }
                    }
                }
            } footer: {
                Text("Only 95% alerts, limits that run out within the hour, and banked resets about to expire come through. The rest wait until quiet hours end.")
            }
        }
        .formStyle(.grouped)
        .task {
            _ = await store.currentAlertPreferences()
        }
    }

    private func binding<Value>(get: @escaping (AlertPreferences) -> Value, set: @escaping (inout AlertPreferences, Value) -> Void) -> Binding<Value> {
        Binding(
            get: { get(store.settings.alertPreferences) },
            set: { value in store.updateAlertPreferences { set(&$0, value) } }
        )
    }

    private func binding<Value>(get keyPath: KeyPath<AlertPreferences, Value>, set: @escaping (inout AlertPreferences, Value) -> Void) -> Binding<Value> {
        binding(get: { $0[keyPath: keyPath] }, set: set)
    }

    private func levelBinding(_ level: Int, _ keyPath: WritableKeyPath<AlertPreferences, [Int]>) -> Binding<Bool> {
        binding(
            get: { $0[keyPath: keyPath].contains(level) },
            set: { preferences, isOn in
                var levels = Set(preferences[keyPath: keyPath])
                if isOn { levels.insert(level) } else { levels.remove(level) }
                preferences[keyPath: keyPath] = levels.sorted()
            }
        )
    }

    static func hourText(_ hour: Int) -> String {
        var components = DateComponents()
        components.hour = hour
        let date = Calendar.current.date(from: components) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }
}

private struct NewsSettings: View {
    @Bindable var store: QuotaStore
    var search = ""
    var onNews: () -> Void

    var body: some View {
        Form {
            SettingsHeaderSection()
            Section {
                Toggle("Check for new models and announcements", isOn: Binding(
                    get: { store.settings.newsEnabled },
                    set: { isOn in
                        store.settings.newsEnabled = isOn
                        if isOn {
                            Task { await store.refreshNews(force: true) }
                        }
                    }
                ))
                SettingsDetails(title: "How often it checks", text: "Checks provider status every 10 minutes, official changelogs and blogs every 15 minutes, OpenRouter's public model list every 30 minutes, and voices every 3 hours — or every 5, 5, 15, and 30 minutes while the News window is on screen. A feed that can't be read is tried again after 5 minutes, then less often, and never sooner than its server asks.")
            } footer: {
                Text("No account, key, or usage is sent.")
            }
            Section {
                LabeledContent {
                    Button("Open Following", action: onNews)
                } label: {
                    Text("Voices and provider status")
                    Text("Follow these in News. The labs and tools below are the same choices.")
                }
            }
            if store.settings.newsEnabled, let news = store.news {
                let found = SettingsSearch.news(news.vendorChoices, query: search)
                if !found.labs.isEmpty {
                    Section {
                        ForEach(found.labs) { lab in
                            followToggle(lab.name, isOn: Binding(
                                get: { news.followedVendors.contains(lab.id) },
                                set: { isOn in
                                    if isOn { news.followedVendors.insert(lab.id) } else { news.followedVendors.remove(lab.id) }
                                }
                            )) {
                                LabMark(vendor: lab.id, name: lab.name, size: 20)
                            }
                        }
                    } header: {
                        SettingsSectionTitle("Labs")
                    }
                }
                if !found.tools.isEmpty {
                    Section {
                        ForEach(found.tools) { source in
                            followToggle(source.name, isOn: Binding(
                                get: { news.isFollowing(source) },
                                set: { news.setFollowing(source, $0) }
                            )) {
                                NewsSourceMark(sourceID: source.id, name: source.name, size: 20)
                            }
                        }
                    } header: {
                        SettingsSectionTitle("Tools")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func followToggle<Mark: View>(_ name: String, isOn: Binding<Bool>, @ViewBuilder mark: () -> Mark) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 8) {
                mark().accessibilityHidden(true)
                Text(name)
            }
        }
    }
}

private struct RelaySettingsSection: View {
    @Bindable var relay: RelayPublisher
    @State private var sendingTest = false

    var body: some View {
        Section {
            if relay.isAvailable {
                Toggle(isOn: $relay.isEnabled) {
                    Text("Send readings to iCloud")
                    Text(relay.statusText)
                }
                TextField("Name on iPhone", text: $relay.label)
                LabeledContent("Test alert") {
                    Button("Send Test Alert") {
                        sendingTest = true
                        Task {
                            await relay.sendTestAlert()
                            sendingTest = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!relay.isEnabled || sendingTest)
                }
            } else {
                Text(relay.statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("Only percentages, reset times, window labels, plan names, and balances go to your private iCloud. Tokens and keys never leave this Mac.")
        }
    }
}

private struct ClaudeBridgeRow: View {
    var isSearched: Bool
    @State private var isExpanded = false
    @State private var isOn: Bool?
    @State private var working = false
    @State private var message: String?
    @State private var overrides: [String] = []
    @State private var replacedLink: String?

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            details
        } label: {
            HStack(spacing: 6) {
                Text("Status-line bridge")
                if let isOn {
                    Text(isOn ? "On" : "Off")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            .accessibilityElement(children: .combine)
        }
        .onChange(of: isSearched, initial: true) { _, isSearched in isExpanded = isSearched }
        .task {
            #if DEBUG
            if UserDefaults.standard.string(forKey: "TokenroomSnapshots") != nil {
                isOn = false
                return
            }
            #endif
            let bridge = ClaudeStatusLineBridge.standard
            let state = await BlockingIO.run { (isInstalled: bridge.isInstalled, replacedLink: bridge.replacedLink()) }
            isOn = state.isInstalled
            replacedLink = state.replacedLink
            if state.replacedLink != nil { isExpanded = true }
        }
        .task(id: isOn) {
            guard isOn == true else {
                overrides = []
                return
            }
            overrides = await BlockingIO.run { ClaudeStatusLineBridge.standard.projectOverrides().map(\.lastPathComponent) }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Read usage from Claude Code's status line", isOn: Binding(
                get: { isOn ?? false },
                set: { apply($0) }
            ))
            .toggleStyle(.checkbox)
            .disabled(isOn == nil || working)
            Text(message ?? "Keeps Claude usage current without Claude's login. Changes only the status line in ~/.claude/settings.json and runs any status line you already have.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isOn == true, !overrides.isEmpty {
                Text("\(overrides.count == 1 ? "A project sets" : "\(overrides.count) projects set") its own status line, which replaces the bridge there: \(overrides.joined(separator: ", ")). Tokenroom never edits project settings.")
                    .font(.system(size: 11))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let replacedLink {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Tokenroom 2.0.0 replaced ~/.claude/settings.json, a link to \(replacedLink), with a file. If you keep it with your dotfiles, link it again; Tokenroom 2.0.1 leaves links alone.")
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss") {
                        self.replacedLink = nil
                        Task { await BlockingIO.run { ClaudeStatusLineBridge.standard.forgetReplacedLink() } }
                    }
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func apply(_ enable: Bool) {
        let bridge = ClaudeStatusLineBridge.standard
        working = true
        Task {
            let outcome = await BlockingIO.run { () -> (isInstalled: Bool, message: String?, replacedLink: String?) in
                do {
                    if enable {
                        try bridge.install()
                    } else {
                        try bridge.uninstall()
                    }
                    return (bridge.isInstalled, nil, bridge.replacedLink())
                } catch let error as ClaudeStatusLineBridge.BridgeError {
                    return (bridge.isInstalled, error.errorDescription, bridge.replacedLink())
                } catch {
                    return (bridge.isInstalled, "Couldn't change ~/.claude/settings.json.", bridge.replacedLink())
                }
            }
            isOn = outcome.isInstalled
            message = outcome.message
            replacedLink = outcome.replacedLink
            working = false
        }
    }
}
