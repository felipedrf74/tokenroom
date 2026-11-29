import SwiftUI
import UserNotifications

/// The Usage tab: windows close to a limit first, then a tile per plan with its weekly (or
/// monthly) limit as a ring and its 5-hour limit as a bar, each with the even-pace mark.
struct UsageView: View {
    @Bindable var store: MobileStore
    @Binding var path: [String]
    var openAlerts: () -> Void = {}
    @State private var showsDisconnected = false
    @State private var notificationsOff = false
    @State private var showsAllClose = false
    /// Why following a tile's window failed, from its context menu.
    @State private var followError: String?
    /// Tile order as of the last look: tiles re-rank by urgency when the tab appears, the app
    /// comes back, or you pull to refresh, not under your finger on a background refresh.
    @State private var order: [String] = []
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TimelineView(PresentationSchedule(boundaries: store.presentationBoundaries)) { tick in
            content(at: tick.date).onChange(of: tick.date, initial: true) { _, date in store.ageReadings(at: date) }
        }
        // Kept current while the tab is on screen with the app in front, like News, a provider's
        // detail included: leaving the tab or the app stops it, and coming back starts it again.
        .task(id: scenePhase != .background) {
            guard scenePhase != .background else { return }
            async let live: Void = store.watchLive()
            async let current: Void = store.keepCurrent(interval: store.liveRefreshInterval)
            _ = await (live, current)
        }
    }

    private func content(at date: Date) -> some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if store.sampleMode {
                        SampleBanner(store: store)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
                    }
                    if !store.sampleMode, !store.readings.isEmpty || !store.disconnected.isEmpty {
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
                    let close = closeWindows(at: date)
                    if !close.isEmpty {
                        CloseToLimitCard(windows: close, date: date, showsAll: $showsAllClose) { id in path = [id] }
                    }
                    if !highlights.isEmpty, !store.readings.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(highlights) { highlight in
                                    Button(action: highlight.action) {
                                        Label(highlight.title, systemImage: highlight.symbol)
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(Capsule().fill(Color(.secondarySystemGroupedBackground)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                        .padding(.horizontal, -20)
                    }
                    if !store.readings.isEmpty {
                        if !close.isEmpty {
                            Text("All plans")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.top, 4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        tiles(at: date)
                    }
                    if !store.disconnected.isEmpty {
                        disconnectedSection
                    }
                }
                // With nothing in it yet, the empty state's overlay takes this column's width.
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Usage")
            .navigationSubtitle(header(at: date) ?? "")
            .navigationDestination(for: String.self) { id in
                if let reading = store.reading(id: id) {
                    ProviderDetailView(reading: reading, date: date)
                } else {
                    // A key removal, account change, or aged-out reading can remove an open provider.
                    Text("Couldn't find a reading for this provider.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                        .navigationTitle(Provider(rawValue: id)?.displayName ?? "Usage")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            .overlay {
                if store.readings.isEmpty, store.disconnected.isEmpty {
                    UsageEmptyState(store: store)
                }
            }
            .refreshable {
                // Pulled: plans a Mac reads are read here too (`MacCoveragePause`).
                store.askLive()
                await store.refresh(force: true, manual: true)
                rank()
            }
            .task {
                await checkNotifications()
            }
            .onAppear(perform: rank)
            .onChange(of: store.readings.map(\.id)) { _, ids in
                // The first readings, or a different set (sample data on or off): rank them now.
                if !ids.contains(where: order.contains) { order = ids }
            }
            .onChange(of: scenePhase) { _, phase in
                // Back from Settings, where notifications may have been turned on.
                if phase == .active {
                    rank()
                    Task { await checkNotifications() }
                }
            }
            .alert("Couldn't follow it", isPresented: Binding(get: { followError != nil }, set: { if !$0 { followError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(followError ?? "")
            }
        }
    }

    /// Two tiles a row, each row as tall as its taller tile; one a row at the accessibility text
    /// sizes.
    private func tiles(at date: Date) -> some View {
        let readings = orderedReadings
        let columns = typeSize >= .xxLarge ? 1 : 2
        let rows = stride(from: 0, to: readings.count, by: columns).map { Array(readings[$0..<min($0 + columns, readings.count)]) }
        return Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(rows, id: \.first?.id) { row in
                GridRow {
                    ForEach(row) { reading in
                        NavigationLink(value: reading.id) {
                            UsageTileView(reading: reading, date: date, showsOrigin: !store.sampleMode, isLive: store.liveState == .live,
                                          warnedWindows: Set(closeWindows(at: date).prefix(showsAllClose ? .max : CloseToLimitCard.rowLimit).filter { $0.provider.id == reading.id }.map(\.window.id)))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            FollowButton(provider: reading.provider) { error in
                                if let error { followError = error }
                            }
                            Button("Details", systemImage: "info.circle") { path = [reading.id] }
                        }
                    }
                    if row.count < columns {
                        Color.clear
                            .gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
    }

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            DisclosureGroup(isExpanded: $showsDisconnected) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(store.disconnected) { reading in
                        DisconnectedRow(reading: reading, reason: connectReason(for: reading))
                    }
                }
                .padding(.top, 10)
            } label: {
                Text("Not connected (\(store.disconnected.count))")
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            Text(disconnectedFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }

    private var orderedReadings: [MobileStore.Reading] {
        UsageTiles.ordered(store.readings, id: \.id, as: order)
    }

    private func rank() {
        order = store.readings.map(\.id)
    }

    private func closeWindows(at date: Date) -> [CloseWindow] {
        UsageTiles.closeWindows(store.readings.map { (provider: $0.provider, history: $0.history) }, now: date)
    }

    private struct Highlight: Identifiable {
        var id: String
        var title: String
        var symbol: String
        var action: () -> Void
    }

    /// Banked resets and alerts that are off. News counts live on the News tab's badge.
    private var highlights: [Highlight] {
        var items: [Highlight] = []
        let banked = store.readings.filter { $0.provider.availableBanked(at: .now) != nil }
        let bankedCount = banked.reduce(0) { $0 + ($1.provider.availableBanked(at: .now)?.available ?? 0) }
        if bankedCount > 0, let first = banked.first {
            items.append(Highlight(id: "banked", title: bankedCount == 1 ? "1 banked reset" : "\(bankedCount) banked resets", symbol: "arrow.counterclockwise") {
                path = [first.id]
            })
        }
        if notificationsOff, !store.sampleMode {
            items.append(Highlight(id: "alerts", title: "Turn on alerts", symbol: "bell.badge") {
                openAlerts()
            })
        }
        return items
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

    private func header(at date: Date) -> String? {
        guard !store.sampleMode, let source = store.sourceSummary else { return nil }
        let stale = store.readings.filter { !$0.provider.isLive }.count
        let staleNote = stale > 0 ? " · \(stale) stale" : ""
        switch store.liveState {
        case .live:
            if let mac = store.liveLabel {
                guard let checked = store.oldestLiveChecked else { return "Live from \(mac)" + staleNote }
                return "Live from \(mac) · checked \(RelativeTime.ago(checked, now: date))" + staleNote
            }
        case .asking:
            return "From \(source) · asking for new readings…" + staleNote
        case .unanswered:
            guard let checked = store.oldestLiveChecked else { return "Your Mac isn't answering" + staleNote }
            return "Your Mac isn't answering · checked \(RelativeTime.ago(checked, now: date))" + staleNote
        case .unreachable:
            return "From \(source) · couldn't reach iCloud" + staleNote
        case .off, .unsupported:
            break
        }
        if store.isRefreshing { return "From \(source) · checking…" + staleNote }
        guard let checked = store.oldestLiveChecked else { return "From \(source)" + staleNote }
        return "From \(source) · checked \(RelativeTime.ago(checked, now: date))" + staleNote
    }

    /// With the connect screen on: why a plan isn't here, when its status doesn't say.
    private func connectReason(for reading: MobileStore.Reading) -> String? {
        guard store.connectOnIPhone, reading.provider.message == nil,
              let provider = Provider(rawValue: reading.id),
              case .needsMac(let reason) = store.connectAction(for: provider)
        else { return nil }
        return reason
    }

    /// Mac providers wait for a sign-in there; this iPhone's key providers for their key to work.
    private var disconnectedFooter: String {
        if store.connectOnIPhone {
            return PhoneConnect.disconnectedFooter(store.disconnected.map { reading in
                Provider(rawValue: reading.id).map { store.connectAction(for: $0) } ?? .needsMac(reason: "")
            })
        }
        let fromKeys = store.disconnected.contains { store.keyedProviders.map(\.rawValue).contains($0.id) }
        let fromMac = store.disconnected.contains { !store.keyedProviders.map(\.rawValue).contains($0.id) }
        switch (fromMac, fromKeys) {
        case (true, true): return "Sign in to these on your Mac, or check their keys in Settings › API Keys."
        case (false, true): return "Check these keys in Settings › API Keys."
        default: return "Sign in to these on your Mac to see them here."
        }
    }
}

/// A failed relay still leaves usable readings on screen. Make the missing sync visible beside
/// those readings rather than making users discover it in Settings or an empty state.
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
                    Button("Retry iCloud") { Task { await store.refresh(force: true) } }
                        .disabled(store.isRefreshing)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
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
    /// The connect screen's reason, when the status has no message of its own.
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

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Sample data")
                    .font(.footnote.weight(.semibold))
                Text("These readings aren't real.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Turn Off") {
                store.sampleMode = false
                Task { await store.refresh(force: true) }
            }
            .font(.footnote)
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

struct UsageEmptyState: View {
    @Bindable var store: MobileStore
    @State private var addsKey = false
    @State private var signsIn = false

    var body: some View {
        Group {
            if store.relayPhase == .loading || store.relayPhase == .idle {
                ProgressView()
            } else {
                ContentUnavailableView {
                    Label(content.title, systemImage: content.symbol)
                } description: {
                    Text(content.description)
                } actions: {
                    if store.relayPhase != .unavailable {
                        Button("Refresh") { Task { await store.refresh(force: true) } }
                            .disabled(store.isRefreshing)
                    }
                    if store.canSignInOnIPhone {
                        Button("Sign In to a Plan") { signsIn = true }
                            .buttonStyle(.borderedProminent)
                        Button("Add an API Key") { addsKey = true }
                    } else {
                        Button("Add an API Key") { addsKey = true }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Try Sample Data") {
                        store.hasOnboarded = true
                        store.sampleMode = true
                    }
                }
            }
        }
        .sheet(isPresented: $signsIn) {
            NavigationStack {
                ConnectView(store: store)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { signsIn = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $addsKey) {
            NavigationStack {
                KeysView(store: store)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { addsKey = false }
                        }
                    }
            }
        }
    }

    /// What this iPhone can read by itself: plans it signs in to, when the Plans screen is on.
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
            ("No readings yet", "laptopcomputer.and.iphone", "Open Tokenroom on your Mac, signed in to the same iCloud account: it sends its readings here. Or \(onThisIPhone) to read providers on this iPhone.")
        }
    }
}

enum PaceStyle {
    static func color(_ severity: Pace.Severity) -> Color {
        switch severity {
        case .critical: TokenroomTokens.criticalText
        case .tight: TokenroomTokens.accentText
        case .watch, .none: .secondary
        }
    }
}
