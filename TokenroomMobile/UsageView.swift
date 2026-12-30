import SwiftUI
import UserNotifications

struct UsageView: View {
    private struct Choice: Equatable {
        var sampleMode: Bool
        var plans: [Provider]
        var xUsage: XSubscription.Choice
    }

    @Bindable var store: MobileStore
    @Binding var path: [String]
    var openAlerts: () -> Void = {}
    @State private var showsDisconnected = false
    @State private var notificationsOff = false
    @State private var followError: String?
    @State private var adding: AddChoice?
    @State private var order = UsageOrder<UsageGroups, Choice>()
    @State private var wasInBackground = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TimelineView(PresentationSchedule(boundaries: store.presentationBoundaries)) { tick in
            content(at: tick.date).onChange(of: tick.date, initial: true) { _, date in store.ageReadings(at: date) }
        }
        .task(id: scenePhase != .background) {
            guard scenePhase != .background else { return }
            async let live: Void = store.watchLive()
            async let current: Void = store.keepCurrent(interval: store.liveRefreshInterval)
            _ = await (live, current)
        }
        .onAppear(perform: order.beginVisit)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { wasInBackground = true }
            guard phase == .active else { return }
            if wasInBackground {
                wasInBackground = false
                order.beginVisit()
            }
            Task { await checkNotifications() }
        }
        .sheet(item: $adding, onDismiss: order.rank) { adding in
            NavigationStack {
                Group {
                    switch adding {
                    case .plan: ConnectView(store: store)
                    case .key: KeysView(store: store)
                    }
                }
            }
            .environment(\.sheetExit, SheetExit { self.adding = nil })
        }
    }

    private func board(_ readings: [MobileStore.Reading], at date: Date) -> UsageBoard {
        UsageBoard(
            readings.map { (provider: $0.provider, history: $0.history, source: $0.source, origin: $0.origin) },
            showsAllClose: true, now: date
        )
    }

    private func content(at date: Date) -> some View {
        let readings = store.readings(at: date)
        let board = board(readings, at: date)
        let plans = Dictionary(zip(readings, board.plans).map { ($0.id, (reading: $0, plan: $1)) }) { first, _ in first }
        let groups = order.showing(board.groups, for: Choice(sampleMode: store.sampleMode, plans: store.localProviders, xUsage: store.xUsageChoice))
        let mixed = !store.sampleMode && board.hasMixedOrigins
        return NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: UsageLayout.gap) {
                    if readings.isEmpty, store.disconnected.isEmpty {
                        UsageEmptyState(store: store, signIn: { adding = .plan }, addKey: { adding = .key })
                    }
                    if store.sampleMode {
                        SampleBanner(store: store)
                    }
                    if !store.sampleMode, !readings.isEmpty || !store.disconnected.isEmpty {
                        RelayStatusNotice(store: store)
                    }
                    if let note = liveNote {
                        Label(note, systemImage: "antenna.radiowaves.left.and.right.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                            .accessibilityIdentifier("tokenroom.live.note")
                    }
                    if !groups.attention.isEmpty {
                        heading("Needs attention")
                        attention((order.showsAll ? groups.attention : groups.leading).compactMap { plans[$0] },
                                  folded: groups.folded.compactMap { plans[$0]?.reading.provider.name },
                                  foldTitle: order.showsAll ? "Show fewer" : groups.foldTitle(reached: board.groups.reached), mixed: mixed, at: date)
                    }
                    if !groups.ready.isEmpty {
                        let ready = groups.ready.compactMap { plans[$0] }
                        heading(ready.contains { $0.reading.provider.isLive } ? "Ready to use" : "Last known")
                            .padding(.top, groups.attention.isEmpty ? 0 : 10)
                        tiles(ready, mixed: mixed, at: date)
                    }
                    if !store.disconnected.isEmpty {
                        disconnectedSection
                            .padding(.top, 10)
                    }
                    if notificationsOff, !store.sampleMode, !readings.isEmpty {
                        alertsOffer
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, UsageLayout.margin)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Usage")
            .navigationSubtitle(header(board, readings: readings, at: date) ?? "")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    addMenu
                }
            }
            .navigationDestination(for: String.self) { id in
                if let reading = store.reading(id: id, at: date) {
                    ProviderDetailView(reading: reading, date: date, refreshNote: store.refreshNote(for: reading, now: date), isLive: store.liveState == .live)
                } else {
                    missingReading(id: id, at: date)
                }
            }
            .refreshable { await refreshUsage() }
            .task {
                await checkNotifications()
            }
            .alert("Couldn't follow it", isPresented: Binding(get: { followError != nil }, set: { if !$0 { followError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(followError ?? "")
            }
        }
    }

    private func refreshUsage() async {
        store.askLive()
        await order.rank { await store.refresh(force: true, manual: true) }
    }

    private func missingReading(id: String, at date: Date) -> some View {
        let isExtra = id == XSubscription.extraRoute
        let provider = isExtra ? Provider.grok : Provider(rawValue: id)
        return ContentUnavailableView {
            Label("No recent reading", systemImage: "chart.bar")
        } description: {
            Text("Refresh to check for new usage or review your connection.")
        } actions: {
            VStack(spacing: 12) {
                if store.sampleMode {
                    SampleBanner(store: store)
                }
                Button(store.isRefreshing ? "Refreshing…" : "Refresh usage") {
                    Task { await refreshUsage() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isRefreshing)
                if let provider {
                    switch store.connectAction(for: provider, now: date) {
                    case .addKey:
                        Button("Manage API keys") { adding = .key }
                    case .signIn where store.canSignInOnIPhone:
                        Button("Manage plans") { adding = .plan }
                    case .signIn, .fromMac, .needsMac:
                        NavigationLink("Connect your Mac") { ConnectMacView(store: store) }
                    }
                } else {
                    Button("Back to Usage") { path = [] }
                }
            }
            .controlSize(.large)
        }
        .navigationTitle(isExtra ? XSubscription.extraName : provider?.displayName ?? "Usage")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var addMenu: some View {
        if store.addChoices.contains(.plan) {
            Menu("Add", systemImage: "plus") {
                Button("Add a plan", systemImage: "person.crop.circle.badge.plus") { adding = .plan }
                Button("Add an API key", systemImage: "key") { adding = .key }
            }
        } else {
            Button("Add an API key", systemImage: "plus") { adding = .key }
        }
    }

    private typealias Entry = (reading: MobileStore.Reading, plan: UsageBoard.Plan)

    private func attention(_ shown: [Entry], folded: [String], foldTitle: String, mixed: Bool, at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.reading.id) { index, entry in
                if index > 0 {
                    rowDivider
                }
                link(entry, at: date) {
                    AttentionRow(
                        reading: entry.reading, plan: entry.plan, date: date, showsOrigin: mixed,
                        isLive: store.liveState == .live, refreshNote: store.refreshNote(for: entry.reading, now: date)
                    )
                }
            }
            if !folded.isEmpty {
                rowDivider
                Button {
                    order.showsAll.toggle()
                } label: {
                    let names = order.showsAll ? nil : Text(folded.joined(separator: ", ")).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if typeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(foldTitle).fontWeight(.medium)
                                names?.multilineTextAlignment(.leading).accessibilityHidden(true)
                            }
                        } else {
                            Text(foldTitle).fontWeight(.medium).layoutPriority(1)
                            names?.lineLimit(1).accessibilityHidden(true)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: order.showsAll ? "chevron.up" : "chevron.down")
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, typeSize.isAccessibilitySize ? 10 : 0)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(RoundedRectangle(cornerRadius: UsageLayout.radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private var rowDivider: some View {
        Divider().padding(.leading, typeSize.isAccessibilitySize ? 14 : 82)
    }

    private func tiles(_ entries: [Entry], mixed: Bool, at date: Date) -> some View {
        let columns = typeSize >= .xxLarge || entries.count == 1 ? 1 : 2
        let rows = stride(from: 0, to: entries.count, by: columns).map { Array(entries[$0..<min($0 + columns, entries.count)]) }
        return Grid(horizontalSpacing: UsageLayout.gap, verticalSpacing: UsageLayout.gap) {
            ForEach(rows, id: \.first?.reading.id) { row in
                GridRow {
                    ForEach(row, id: \.reading.id) { entry in
                        link(entry, at: date) {
                            UsageTileView(
                                reading: entry.reading, plan: entry.plan, date: date, showsOrigin: mixed,
                                isLive: store.liveState == .live, refreshNote: store.refreshNote(for: entry.reading, now: date)
                            )
                        }
                    }
                    if row.count < columns {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
    }

    private func link(_ entry: Entry, at date: Date, @ViewBuilder label: () -> some View) -> some View {
        let provider = entry.reading.provider
        let route = provider.usageRoute
        return NavigationLink(value: route, label: label)
            .buttonStyle(.plain)
            .contextMenu {
                FollowButtons(provider: provider, lead: entry.plan.summary.lead?.id, date: date, forecast: { window in
                    UsageRanking.pace(for: window, in: provider, history: entry.reading.history[window.id])
                }) { error in
                    if let error { followError = error }
                }
                Button("Details", systemImage: "info.circle") { path = [route] }
            }
    }

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $showsDisconnected) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(store.disconnected) { reading in
                        DisconnectedRow(reading: reading, reason: connectReason(for: reading))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
            } label: {
                Text("Not connected (\(store.disconnected.count))")
                    .frame(minHeight: 28)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: UsageLayout.radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            Text(disconnectedFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
        }
    }

    private var alertsOffer: some View {
        Button(action: openAlerts) {
            Label("Turn on alerts", systemImage: "bell.badge")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: UsageLayout.radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .padding(.top, 10)
    }

    private func checkNotifications() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsOff = status == .denied || status == .notDetermined
    }

    private var liveNote: String? {
        guard !store.sampleMode else { return nil }
        switch store.liveState {
        case .unsupported: return "Update Tokenroom on your Mac to see usage live here."
        case .unanswered: return "Asked your Mac for new readings 45 seconds ago and heard nothing back. It may be asleep, offline, or have iPhone sync off."
        case .unreachable: return "This iPhone couldn't reach iCloud to ask your Mac for new readings. Trying again soon."
        case .off, .asking, .live: return nil
        }
    }

    private func header(_ board: UsageBoard, readings: [MobileStore.Reading], at date: Date) -> String? {
        guard !store.sampleMode, let source = board.sourceSummary else { return nil }
        let stale = board.staleCount
        let staleNote = stale > 0 ? " · \(stale) stale" : ""
        switch store.liveState {
        case .live:
            if let mac = store.liveLabel {
                guard let checked = readings.oldestLiveChecked else { return "Live from \(mac)" + staleNote }
                return "Live from \(mac) · checked \(RelativeTime.ago(checked, now: date))" + staleNote
            }
        case .asking:
            return "From \(source) · asking for new readings…" + staleNote
        case .unanswered:
            guard let checked = readings.oldestLiveChecked else { return "Your Mac isn't answering" + staleNote }
            return "Your Mac isn't answering · checked \(RelativeTime.ago(checked, now: date))" + staleNote
        case .unreachable:
            return "From \(source) · couldn't reach iCloud" + staleNote
        case .off, .unsupported:
            break
        }
        if store.isRefreshing { return "From \(source) · checking…" + staleNote }
        guard let checked = readings.oldestLiveChecked else { return "From \(source)" + staleNote }
        return "From \(source) · checked \(RelativeTime.ago(checked, now: date))" + staleNote
    }

    private func connectReason(for reading: MobileStore.Reading) -> String? {
        guard store.connectOnIPhone, reading.provider.message == nil,
              let provider = Provider(rawValue: reading.id),
              case .needsMac(let reason) = store.connectAction(for: provider)
        else { return nil }
        return reason
    }

    private var disconnectedFooter: String {
        if store.connectOnIPhone {
            return Self.disconnectedFooter(for: store.disconnected, sessionProviders: store.sessionProviders) { provider in
                let action = store.connectAction(for: provider)
                return action == .signIn && !store.canSignInOnIPhone ? .needsMac(reason: "") : action
            }
        }
        let fromKeys = store.disconnected.contains { store.keyedProviders.map(\.rawValue).contains($0.id) }
        let fromMac = store.disconnected.contains { !store.keyedProviders.map(\.rawValue).contains($0.id) }
        switch (fromMac, fromKeys) {
        case (true, true): return "Sign in to these on your Mac, or check their keys in Settings › API keys."
        case (false, true): return "Check these keys in Settings › API keys."
        default: return "Sign in to these on your Mac to see them here."
        }
    }

    static func disconnectedFooter(for readings: [MobileStore.Reading], sessionProviders: [Provider],
                                   action: (Provider) -> PhoneConnect.Action) -> String {
        var retry: [String] = []
        var setup: [(name: String, action: PhoneConnect.Action)] = []
        for reading in readings {
            let provider = Provider(rawValue: reading.id)
            if reading.origin == .thisPhone, reading.provider.state == "unreachable",
               let provider, sessionProviders.contains(provider) {
                retry.append(reading.provider.name)
            } else {
                setup.append((reading.provider.name, provider.map(action) ?? .needsMac(reason: "")))
            }
        }
        guard !retry.isEmpty else { return PhoneConnect.disconnectedFooter(setup.map(\.action)) }

        var advice = ["Try refreshing \(retry.formatted()) later."]
        let plans = setup.filter { $0.action == .signIn }.map(\.name)
        let keys = setup.filter { $0.action == .addKey }.map(\.name)
        let mac = setup.filter { $0.action != .signIn && $0.action != .addKey }.map(\.name)
        if !plans.isEmpty { advice.append("Sign in to \(plans.formatted()) in Settings › Plans.") }
        if !keys.isEmpty { advice.append("Check the keys for \(keys.formatted()) in Settings › API keys.") }
        if !mac.isEmpty { advice.append("Use Tokenroom on a Mac for \(mac.formatted()).") }
        return advice.joined(separator: " ")
    }
}

private struct RelayStatusNotice: View {
    var store: MobileStore

    var body: some View {
        if let notice {
            VStack(alignment: .leading, spacing: 8) {
                Label(notice.title, systemImage: "exclamationmark.icloud")
                    .font(.subheadline.weight(.semibold))
                Text(notice.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if notice.canRetry {
                    Button("Try again") { Task { await store.refresh(force: true) } }
                        .disabled(store.isRefreshing)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: UsageLayout.radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
    }

    private var notice: (title: String, detail: String, canRetry: Bool)? {
        switch store.relayPhase {
        case .failed(let message):
            return (message, "Couldn't sync readings with your other devices. Available readings stay below; check each provider's last successful check.", true)
        case .noAccount:
            return ("Sign in to iCloud", "Use the same Apple Account on your devices to sync usage. Providers added with keys can still check on this iPhone.", true)
        case .unavailable:
            return (store.relayIsInThisBuild ? "Tokenroom can't access iCloud" : "iCloud isn't available in this build", "Readings can't sync to your other devices. Providers added with keys can still check on this iPhone.", false)
        case .ready where store.needsNewerApp:
            return ("Update Tokenroom", "Some readings from your other devices need a newer version of this app. Available readings stay below.", false)
        default:
            return nil
        }
    }
}

private struct DisconnectedRow: View {
    var reading: MobileStore.Reading
    var reason: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            ProviderMark(provider: reading.provider, size: 28)
                .opacity(0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(reading.provider.name)
                if let message = reading.provider.message ?? reason {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SampleBanner: View {
    @Bindable var store: MobileStore
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Label("Sample data, not your usage", systemImage: "sparkles")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Button("Turn off") {
                store.sampleMode = false
                Task { await store.refresh(force: true) }
            }
            .fontWeight(.medium)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .font(.footnote)
        .padding(.horizontal, 4)
    }
}

struct UsageEmptyState: View {
    @Bindable var store: MobileStore
    var signIn: () -> Void
    var addKey: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: content.symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                Text(content.title)
                    .font(.title3.weight(.semibold))
                Text(content.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if isCheckingCloud {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking iCloud for readings from your Mac…")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                }
            }

            VStack(spacing: 10) {
                if store.canSignInOnIPhone {
                    Button(action: signIn) {
                        Text("Sign in to a plan")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Button(action: addKey) {
                        Text("Add an API key")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                } else {
                    Button(action: addKey) {
                        Text("Add an API key")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                HStack(spacing: 16) {
                    if store.relayPhase != .unavailable {
                        Button("Refresh") { Task { await store.refresh(force: true) } }
                            .disabled(store.isRefreshing || isCheckingCloud)
                            .frame(minHeight: 44)
                    }
                    Button("Try sample data") {
                        store.hasOnboarded = true
                        store.sampleMode = true
                    }
                    .frame(minHeight: 44)
                }
                .font(.subheadline.weight(.medium))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: UsageLayout.radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private var isCheckingCloud: Bool {
        store.relayPhase == .loading || store.relayPhase == .idle
    }

    private var onThisIPhone: String {
        store.canSignInOnIPhone ? "sign in to a plan or add an API key" : "add an API key"
    }

    private var content: (title: String, symbol: String, description: String) {
        switch store.relayPhase {
        case .unavailable:
            ("No readings yet", "key", "\(store.relayUnavailableText) \(onThisIPhone.capitalizedFirst) to read providers on this iPhone.")
        case .noAccount:
            ("Sign in to iCloud", "icloud.slash", "Use the same Apple Account as your Mac to see its readings, or \(onThisIPhone).")
        case .failed(let message):
            (message, "exclamationmark.icloud", "Pull down to try again, or \(onThisIPhone).")
        case .ready where store.needsNewerApp:
            ("Update Tokenroom", "arrow.down.app", "Your Mac sends readings this version can't read yet.")
        default:
            if store.canSignInOnIPhone {
                ("No readings yet", "iphone", "Sign in to Codex, Grok Build, Cursor, or Grok Bot, or add an API key, and this iPhone checks usage itself. No Mac needed. Tokenroom on a Mac can also send its readings here through your iCloud.")
            } else {
                ("No readings yet", "laptopcomputer.and.iphone", "Open Tokenroom on your Mac, signed in to the same iCloud account: it sends its readings here. Or \(onThisIPhone) to read providers on this iPhone.")
            }
        }
    }
}
