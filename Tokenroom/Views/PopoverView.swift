import AppKit
import SwiftUI

struct PopoverView: View {
    @Bindable var store: QuotaStore
    var order: PopoverOrder
    var onSettings: (SettingsTab?) -> Void
    var onNews: (NewsSection) -> Void
    var onClose: () -> Void
    @State private var showsDisconnected = false
    @State private var expanded: Set<Provider>
    @State private var selectedProvider: Provider?
    @State private var previewProvider: Provider?
    @AppStorage("orbit.showRemaining") private var showRemaining = false
    @AppStorage("orbit.showResets") private var showResets = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var style: PopoverStyle { store.settings.popoverStyle }
    private var isClassic: Bool { style == .classic }
    private var detailProvider: Provider? {
        guard !isClassic, let selectedProvider, store.popoverProviders.contains(selectedProvider), hasReading(selectedProvider) else { return nil }
        return selectedProvider
    }

    init(store: QuotaStore, order: PopoverOrder = PopoverOrder(), onSettings: @escaping (SettingsTab?) -> Void, onNews: @escaping (NewsSection) -> Void = { _ in }, onClose: @escaping () -> Void = {}, expanded: Set<Provider> = []) {
        self.store = store
        self.order = order
        self.onSettings = onSettings
        self.onNews = onNews
        self.onClose = onClose
        _expanded = State(initialValue: expanded)
        _selectedProvider = State(initialValue: expanded.sorted { $0.rawValue < $1.rawValue }.first)
    }

    var body: some View {
        let providers = store.popoverProviders
        let detail = detailProvider
        let groups = providers.isEmpty || detail != nil ? PopoverGroups() : order.groups(store)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, sideInset)
                .padding(.top, 14)
                .padding(.bottom, 10)

            if store.showsLegacyNotice {
                legacyNotice
                    .padding(.horizontal, TokenroomTokens.cardPadding)
                    .padding(.bottom, TokenroomTokens.cardGap)
            }

            if providers.isEmpty {
                emptyProviders
                    .padding(.horizontal, TokenroomTokens.cardPadding)
                    .padding(.bottom, 8)
            } else {
                if let provider = detail {
                    ViewThatFits(in: .vertical) {
                        providerDetail(provider)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView {
                            providerDetail(provider).padding(.bottom, 16)
                        }
                        .mask(Self.scrollFade)
                    }
                    .frame(maxHeight: 560)
                    .id(provider)
                } else {
                    ViewThatFits(in: .vertical) {
                        providerList(groups)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollViewReader { proxy in
                            ScrollView {
                                providerList(groups).padding(.bottom, 24)
                            }
                            .mask(Self.scrollFade)
                            .onChange(of: previewProvider, initial: true) { _, provider in
                                if let provider { proxy.scrollTo(provider.rawValue) }
                            }
                        }
                    }
                    .frame(maxHeight: groups.isSplit && showsBanked(groups.shown) ? 600 : 560)
                }
            }

            if !groups.isSplit {
                bankedResets(groups.shown)
                    .padding(.horizontal, sideInset)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
            }

            Divider()
                .opacity(0.7)

            footer
                .padding(.horizontal, sideInset)
                .padding(.vertical, 10)
        }
        .transaction { $0.animation = nil }
        .modifier(PageFade(page: detailProvider, isOn: !reduceMotion))
        .frame(width: style.width)
        .background {
            PopoverSurface(style: style)
            shortcuts(groups)
        }
        .environment(\.colorScheme, style == .instrument ? .dark : colorScheme)
        .onChange(of: style) { _, _ in
            selectedProvider = nil
            previewProvider = nil
        }
        .onChange(of: detail) { _, detail in
            if detail == nil { selectedProvider = nil }
            previewProvider = nil
        }
        .onChange(of: previewProvider.map { groups.shown.contains($0) && PopoverProviderView.usesStyledReading(store.presentationStatus(for: $0)) }) { _, available in
            if available == false { previewProvider = nil }
        }
    }

    private func shortcuts(_ groups: PopoverGroups) -> some View {
        ZStack {
            Button(action: dismissOrBack) { EmptyView() }
                .keyboardShortcut(.cancelAction)
            if detailProvider == nil {
                let numbers = shortcutNumbers(groups)
                ForEach(onScreen(groups).filter { numbers[$0] != nil }) { provider in
                    Button { open(provider) } label: { EmptyView() }
                        .keyboardShortcut(KeyEquivalent(Character("\(numbers[provider] ?? 0)")), modifiers: .command)
                }
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func onScreen(_ groups: PopoverGroups) -> [Provider] {
        groups.onScreen(showsAll: order.showsAllUrgent, includesOverflow: style == .orbit)
    }

    private func shortcutNumbers(_ groups: PopoverGroups) -> [Provider: Int] {
        Dictionary(uniqueKeysWithValues: onScreen(groups).prefix(9).enumerated()
            .filter { hasReading($0.element) }.map { ($0.element, $0.offset + 1) })
    }

    private func hasReading(_ provider: Provider) -> Bool { store.presentationStatus(for: provider).snapshot != nil }

    private func open(_ provider: Provider) {
        if isClassic { toggle(provider) } else { selectedProvider = provider }
    }

    private func dismissOrBack() {
        if detailProvider != nil {
            selectedProvider = nil
        } else if previewProvider != nil {
            previewProvider = nil
        } else {
            onClose()
        }
    }

    private static var scrollFade: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 18)
        }
    }

    private var sideInset: CGFloat { isClassic ? TokenroomTokens.cardPadding : 20 }

    private func providerDetail(_ provider: Provider) -> some View {
        PopoverProviderView(card: providerCard(provider, expanded: true, compact: false), style: style, showsDetails: true)
    }

    private func providerList(_ groups: PopoverGroups) -> some View {
        let connected = groups.shown
        let isDense = isClassic ? connected.count > 5 : connected.count > 6
        let numbers = shortcutNumbers(groups)
        return VStack(alignment: .leading, spacing: TokenroomTokens.cardGap) {
            if groups.isSplit {
                group("Needs attention", order.showsAllUrgent ? groups.attention : groups.leading, isDense: isDense, numbers: numbers, folded: groups.folded, foldTitle: style == .orbit ? groups.moveTitle : groups.foldTitle, banked: connected)
                group("Ready to use", groups.ready, isDense: isDense, numbers: numbers, banked: groups.attention.isEmpty ? connected : [])
                if style == .orbit && !order.showsAllUrgent {
                    group("Also needs attention", groups.folded, isDense: isDense, numbers: numbers)
                }
                group(unreadTitle(groups.unread), groups.unread, isDense: isDense, numbers: numbers)
            } else if !connected.isEmpty {
                cards(connected, isDense: isDense, numbers: numbers)
            }
            if store.settings.sharedXSource == nil, connected.filter(XSubscription.connections.contains).count > 1 {
                Button { onSettings(.providers) } label: {
                    HStack(spacing: 8) {
                        XSubscriptionMark(size: 13)
                            .foregroundStyle(.secondary)
                        Text("Set up shared X usage")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, sideInset)
                .padding(.top, 2)
            }
            let disconnected = groups.disconnected
            if connected.isEmpty {
                cards(disconnected, isDense: isDense)
            } else if !disconnected.isEmpty {
                Button {
                    showsDisconnected.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showsDisconnected ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Not connected (\(disconnected.count))")
                        Spacer()
                    }
                    .font(.system(size: TokenroomTokens.captionSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, sideInset)
                .accessibilityLabel("Not connected, \(disconnected.count) provider\(disconnected.count == 1 ? "" : "s")")
                .accessibilityValue(showsDisconnected ? "Expanded" : "Collapsed")
                if showsDisconnected {
                    cards(disconnected, isDense: isDense)
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func unreadTitle(_ providers: [Provider]) -> String {
        providers.allSatisfy(hasReading) ? "New readings" : "No reading yet"
    }

    @ViewBuilder
    private func group(_ title: String, _ providers: [Provider], isDense: Bool, numbers: [Provider: Int], folded: [Provider] = [], foldTitle: String = "", banked: [Provider] = []) -> some View {
        if !providers.isEmpty {
            VStack(alignment: .leading, spacing: isClassic ? 6 : 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    bankedResets(banked)
                }
                .padding(.horizontal, isClassic ? TokenroomTokens.cardPadding + 2 : 20)
                .padding(.top, showsBanked(banked) ? 2 : 6)
                cards(providers, isDense: isDense, numbers: numbers)
                if !folded.isEmpty { foldRow(folded, title: foldTitle) }
            }
        }
    }

    private func foldRow(_ folded: [Provider], title: String) -> some View {
        let title = style == .orbit
            ? (order.showsAllUrgent ? "Keep ready plans near the top" : title)
            : (order.showsAllUrgent ? "Show fewer" : title)
        let pointsUp = style == .orbit ? !order.showsAllUrgent : order.showsAllUrgent
        return Button { order.showsAllUrgent.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: pointsUp ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .layoutPriority(1)
                if !order.showsAllUrgent {
                    Text(folded.map(store.usageTitle).joined(separator: ", "))
                        .font(.system(size: 12))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, isClassic ? TokenroomTokens.cardPadding + 2 : 20)
        .accessibilityLabel(title)
        .accessibilityHint(style == .orbit && !order.showsAllUrgent ? "Group these plans above Ready to use" : "Plans that need attention")
        .help(folded.map(store.usageTitle).joined(separator: ", "))
    }

    @ViewBuilder
    private func cards(_ providers: [Provider], isDense: Bool, numbers: [Provider: Int] = [:]) -> some View {
        if style == .orbit {
            OrbitGrid(cards: providers.map { providerCard($0, expanded: false, compact: false) },
                      numbers: numbers, isDense: isDense, showRemaining: showRemaining, showResets: showResets,
                      preview: $previewProvider, open: open)
        } else {
            providerRows(providers, isDense: isDense, numbers: numbers)
        }
    }

    private func providerRows(_ providers: [Provider], isDense: Bool, numbers: [Provider: Int]) -> some View {
        let spacing: CGFloat = isClassic ? (isDense ? 6 : TokenroomTokens.cardGap) : 0
        return VStack(spacing: spacing) {
            ForEach(Array(providers.enumerated()), id: \.element) { index, provider in
                if isClassic {
                    providerCard(provider, expanded: expanded.contains(provider), compact: isDense)
                } else {
                    PopoverProviderView(card: providerCard(provider, expanded: false, compact: false), style: style, rowIndex: index,
                                        isDense: isDense, shortcut: numbers[provider]) {
                        selectedProvider = provider
                    }
                    if provider != providers.last { rowDivider }
                }
            }
        }
        .padding(.horizontal, isClassic ? TokenroomTokens.cardPadding : 0)
    }

    @ViewBuilder
    private var rowDivider: some View {
        switch style {
        case .strata:
            Rectangle().fill(TokenroomTokens.quietHairline).frame(height: 0.5)
        case .aurora:
            Rectangle().fill(TokenroomTokens.quietHairline).frame(height: 0.5).padding(.horizontal, 20)
        default:
            Divider().opacity(style == .instrument ? 0.55 : 0.75).padding(.horizontal, 20)
        }
    }

    func providerCard(_ provider: Provider, expanded: Bool, compact: Bool) -> ProviderCard {
        let status = store.presentationStatus(for: provider)
        let retryAt: Date? = if case .unreachable(nil) = status {
            store.retryAvailableAt(for: provider)
        } else { nil }
        return ProviderCard(
            provider: provider, status: status, checkedAt: store.lastChecked(provider),
            pace: store.pace(for: provider, now: store.presentationNow),
            windowPaces: store.windowPaces(for: provider, now: store.presentationNow),
            weeks: store.weeks(for: provider), isExpanded: expanded, isCompact: compact,
            onToggleExpanded: { if isClassic { toggle(provider) } else { selectedProvider = provider } },
            signInPhase: store.signIn.phase, onSignIn: { store.signIn.signIn(provider) },
            onCancelSignIn: { store.signIn.cancel() }, onInstall: { store.signIn.openInstallPage(provider) },
            onRetry: { Task { await store.refresh(force: true, providers: [provider]) } },
            retryAt: retryAt,
            date: store.presentationNow, showsSharedXPlan: store.activeSharedXSource == provider, usageTitle: store.usageTitle(provider)
        )
    }

    private func toggle(_ provider: Provider) {
        if expanded.contains(provider) {
            expanded.remove(provider)
        } else {
            expanded.insert(provider)
        }
    }

    private func showsBanked(_ connected: [Provider]) -> Bool {
        let banked = store.bankedResets(among: connected)
        return banked.count > 0 && !(isClassic && banked.providers.allSatisfy(expanded.contains))
    }

    @ViewBuilder
    private func bankedResets(_ connected: [Provider]) -> some View {
        if showsBanked(connected) {
            let banked = store.bankedResets(among: connected)
            Button {
                if isClassic { expanded.formUnion(banked.providers) } else { selectedProvider = banked.providers.first }
            } label: {
                Label(banked.count == 1 ? "1 banked reset" : "\(banked.count) banked resets", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Resets you can use when a limit runs out")
        }
    }

    private var unseenNews: Int {
        guard store.settings.newsEnabled, let news = store.news else { return 0 }
        return news.unseenModelCount + news.unseenReleaseCount
    }

    private var legacyNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tokenroom replaces Headroom")
                .font(.system(size: TokenroomTokens.popoverNameSize, weight: .semibold))
            Text("Quit Headroom, remove it from Login Items in System Settings › General, and move it to the Trash so only one extra runs.")
                .font(.system(size: TokenroomTokens.captionSize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Launch Tokenroom at login", isOn: $store.settings.launchAtLogin)
                .toggleStyle(.checkbox)
                .font(.system(size: TokenroomTokens.captionSize))
            HStack(spacing: 12) {
                if LegacyMigration.isLegacyAppRunning {
                    Button("Quit Headroom") {
                        store.quitLegacyApp()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if let url = LegacyMigration.legacyAppURL {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: TokenroomTokens.captionSize, weight: .medium))
                }
                Button("Dismiss") {
                    store.dismissLegacyNotice()
                }
                .buttonStyle(.plain)
                .font(.system(size: TokenroomTokens.captionSize, weight: .medium))
            }
        }
        .padding(TokenroomTokens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    private var emptyProviders: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No providers on")
                .font(.system(size: TokenroomTokens.popoverNameSize, weight: .semibold))
            Text("Turn on the tools you use, such as Claude, Codex, Cursor, or Copilot, and sign in to see how much you have left.")
                .font(.system(size: TokenroomTokens.captionSize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Choose providers…") { onSettings(.providers) }
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 4)
        }
        .padding(.horizontal, isClassic ? 2 : 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var syncProblem: String? {
        guard let relay = store.relay else { return nil }
        switch relay.state {
        case .failed: return "Couldn't sync with iCloud"
        case .unavailable, .off, .waiting, .noAccount, .paused, .sent: return nil
        }
    }

    var checkedHeaderText: String {
        if store.isRefreshing, let progress = checkingText { return progress }
        let shown = store.popoverProviders.filter { !(store.statuses[$0] ?? .loading).isDisconnected }
        let oldestCheck = detailProvider.map(store.lastChecked) ?? shown.compactMap { store.lastChecked($0) }.min()
        guard let oldestCheck else { return "Not checked yet" }
        return "Checked \(RelativeTime.ago(oldestCheck, now: store.presentationNow))"
    }

    private var checkingText: String? {
        let checking = store.checkingProviders
        if let detailProvider { return checking.contains(detailProvider) ? "Checking…" : nil }
        return checking.count == 1 ? "Checking \(store.usageTitle(checking[0]))…" : "Checking…"
    }

    private var header: some View {
        HStack(spacing: 10) {
            if detailProvider != nil {
                Button { selectedProvider = nil } label: {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 20, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityLabel("Back to all providers")
                .help("Back to all providers (⌘[)")
            }
            if let provider = detailProvider {
                ProviderMark(provider: provider, size: 26, showsSharedXPlan: store.activeSharedXSource == provider)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(detailProvider.map(store.usageTitle) ?? "Tokenroom")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                HStack(spacing: 5) {
                    if !store.popoverProviders.isEmpty { Text(checkedHeaderText).fixedSize(horizontal: false, vertical: true) }
                    if let relay = store.relay, case .sent(let date) = relay.state {
                        Image(systemName: "checkmark.icloud")
                            .imageScale(.small)
                            .help("Sent to your iPhone and Watch \(RelativeTime.ago(date, now: store.presentationNow))")
                            .accessibilityLabel("Sent to your iPhone and Watch \(RelativeTime.ago(date, now: store.presentationNow))")
                    }
                }
                .font(.system(size: TokenroomTokens.captionSize))
                .foregroundStyle(.secondary)
                if let problem = syncProblem {
                    Button { onSettings(.iPhone) } label: {
                        Label(problem, systemImage: "exclamationmark.icloud")
                            .font(.system(size: TokenroomTokens.captionSize, weight: .medium))
                            .foregroundStyle(TokenroomTokens.accentText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                    .help(store.relay?.statusText ?? "")
                }
            }
            Spacer(minLength: 8)
            if style == .orbit, detailProvider == nil, store.popoverProviders.contains(where: hasOrbitMeter) {
                OrbitControls(showRemaining: $showRemaining, showResets: $showResets)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Menu {
                Picker("Popover style", selection: $store.settings.popoverStyle) {
                    ForEach(PopoverStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
            } label: {
                Image(systemName: "paintpalette").font(.system(size: 13)).frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Popover style, \(style.title)")
            .help("Popover style · \(style.title)")
            Button {
                Task { await order.refresh(store) }
            } label: {
                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 26, height: 26)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: .command)
            .disabled(store.isRefreshing)
            .help("Refresh (⌘R)")
            .accessibilityLabel("Refresh")
        }
    }

    private func hasOrbitMeter(_ provider: Provider) -> Bool {
        let status = store.presentationStatus(for: provider)
        return PopoverProviderView.usesStyledReading(status) && status.snapshot?.windows.contains(where: \.isMetered) == true
    }

    private var footer: some View {
        HStack(spacing: 14) {
            let count = unseenNews
            Button {
                onSettings(nil)
            } label: {
                Label("Settings", systemImage: "gearshape").contentShape(Rectangle())
            }
            .keyboardShortcut(",", modifiers: .command)
            .help("Settings (⌘,)")
            Button {
                onNews(.today)
            } label: {
                HStack(spacing: 5) {
                    Label("News", systemImage: "newspaper")
                    if count > 0 {
                        Text(count > 99 ? "99+" : "\(count)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.1)))
                    }
                }
                .contentShape(Rectangle())
            }
            .keyboardShortcut("n", modifiers: .command)
            .help(count > 0 ? "News, \(count) new (⌘N)" : "News (⌘N)")
            .accessibilityLabel(count > 0 ? "News, \(count) new" : "News")
            Spacer()
            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power").contentShape(Rectangle())
            }
            .keyboardShortcut("q", modifiers: .command)
            .help("Quit Tokenroom (⌘Q)")
            .accessibilityLabel("Quit Tokenroom")
        }
        .buttonStyle(.plain)
        .labelStyle(.titleAndIcon)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(minHeight: 22)
    }
}

private struct PageFade: ViewModifier {
    var page: Provider?
    var isOn: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: page) { view, opacity in
            view.opacity(opacity)
        } keyframes: { _ in
            MoveKeyframe(isOn ? 0.0 : 1.0)
            LinearKeyframe(1.0, duration: 0.14)
        }
    }
}
