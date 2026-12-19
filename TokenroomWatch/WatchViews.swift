import SwiftUI

struct WatchRootView: View {
    var store: WatchStore
    var date: Date = .now
    @State private var path: [String] = []

    private var items: [ReadingCache.Item] { store.items(at: date) }

    var body: some View {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "TokenroomSmartStack") {
            WatchSmartStackGallery(date: date)
        } else if UserDefaults.standard.bool(forKey: "TokenroomGallery") {
            WatchComplicationGallery(date: date)
        } else {
            list
        }
        #else
        list
        #endif
    }

    private var list: some View {
        NavigationStack(path: $path) {
            Group {
                if items.isEmpty {
                    WatchEmptyView(store: store)
                } else {
                    List {
                        if store.problem == .unreachable {
                            Label("Couldn't reach iCloud. Showing saved readings.", systemImage: "icloud.slash")
                                .font(.footnote)
                        }
                        ForEach(items) { item in
                            NavigationLink(value: item.provider.usageRoute) {
                                WatchRow(item: item, date: date)
                            }
                        }
                        Button(store.isRefreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise") {
                            Task { await store.refresh(force: true) }
                        }.disabled(store.isRefreshing)
                        let stale = items.filter { !$0.provider.isLive }.count
                        if stale > 0 || store.cache?.isSample == true || items.contains(where: { ($0.provider.checkedAt ?? $0.provider.fetchedAt) != nil }) {
                            VStack(alignment: .leading, spacing: 3) {
                                if stale > 0 { Text("\(stale) stale reading\(stale == 1 ? "" : "s")") }
                                if store.cache?.isSample == true {
                                    Text("Sample data")
                                } else if let checked = items.compactMap({ $0.provider.checkedAt ?? $0.provider.fetchedAt }).min() {
                                    Text("Checked \(RelativeTime.ago(checked, now: date))")
                                }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .navigationTitle("Tokenroom")
            .navigationDestination(for: String.self) { id in
                if let item = store.item(id: id, at: date) {
                    WatchDetailView(item: item, date: date)
                } else {
                    Text("Couldn't find a reading for this provider.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .onOpenURL { url in
            if case .provider(let id) = DeepLink(url) {
                store.openedProvider = id
            } else {
                store.openedProvider = nil
                path = []
            }
        }
        .onChange(of: store.openedProvider, initial: true) { _, _ in openRequestedProvider() }
        .onChange(of: items.map(\.id)) { _, _ in openRequestedProvider() }
    }

    private func openRequestedProvider() {
        guard let id = store.openedProvider, store.item(id: id, at: date) != nil else { return }
        path = [id]
        store.openedProvider = nil
    }
}

private struct WatchEmptyView: View {
    var store: WatchStore

    var body: some View {
        if store.isRefreshing {
            ProgressView()
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                    if offersConnect {
                        Button("Set up on iPhone", systemImage: "iphone") { store.openConnectOnPhone() }
                    }
                    Button("Retry", systemImage: "arrow.clockwise") { Task { await store.refresh(force: true) } }
                }
            }
        }
    }

    private var offersConnect: Bool {
        store.problem == nil && store.canOpenConnectOnPhone
    }

    private var symbol: String {
        switch store.problem {
        case .noAccount: "person.crop.circle.badge.questionmark"
        case .unreachable: "icloud.slash"
        case nil: "gauge.with.dots.needle.50percent"
        }
    }

    private var title: String {
        switch store.problem {
        case .noAccount: "Sign in to iCloud"
        case .unreachable: "Couldn't reach iCloud"
        case nil: "No readings yet"
        }
    }

    private var message: String {
        switch store.problem {
        case .noAccount: "Use the same Apple Account on this Watch as on your iPhone and Mac."
        case .unreachable: "The Watch shows what your iPhone and Mac send through iCloud. It tries again soon."
        case nil where offersConnect: "Open Tokenroom on your iPhone."
        case nil: "Open Tokenroom on your iPhone or Mac."
        }
    }
}

private struct WatchRow: View {
    var item: ReadingCache.Item
    var date: Date

    var body: some View {
        let provider = item.provider
        let window = provider.sharedXConnections == nil ? provider.leadWindow(now: date, history: item.history) : provider.primaryWindow
        let tracks = provider.quotaTracks(now: date)
        if let pair = provider.weeklyPair(now: date), let tracks {
            WatchWeeklySummary(item: item, pair: pair, tracks: tracks, date: date)
        } else if let window, window.isMetered, let tracks {
            VStack(alignment: .leading, spacing: 4) {
                WatchQuotaSummary(item: item, tracks: tracks, date: date)
                let primaryMissing = provider.primaryQuota.map { $0.id != window.id && !tracks.contains($0) } ?? false
                if let warning = UsageRanking.limitWarning(for: provider, tracks: tracks, now: date) {
                    Text(warning).font(.caption2.weight(.semibold))
                        .foregroundStyle(TokenroomTokens.criticalText)
                } else if primaryMissing || provider.windows.contains(where: { $0.isAwaitingReading(at: date) }),
                          let note = ReadingText.attention(provider, now: date, lead: window) {
                    Text(note).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                if !tracks.contains(window) {
                    Text("\(window.displayTitle) · \(ReadingText.headline(window, now: date)) used")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(headlineColor(window, isLive: provider.isLive, now: date))
                    if let reset = ReadingText.reset(window, now: date) {
                        Text(reset.capitalizedFirst).font(.caption2).foregroundStyle(.secondary)
                    }
                } else if window.resetsAt != nil {
                    watchCountdown(window)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        } else {
            standardRow(provider: provider, window: window)
        }
    }

    private func standardRow(provider: RelayProvider, window: RelayWindow?) -> some View {
        HStack(spacing: 8) {
            if let window, window.isMetered {
                let pace = item.pace(for: window, now: date)
                UsageRing(used: window.used, isStale: !provider.isLive || window.isAwaitingReading(at: date), label: "",
                          paceMark: pace?.elapsedFraction,
                          isAwaitingReading: window.isAwaitingReading(at: date), tint: provider.paceTone(for: window, pace: pace, now: date).color())
                    .frame(width: 34, height: 34)
                    .overlay { ProviderMark(provider: provider, size: 19) }
            } else {
                ProviderMark(provider: provider, size: 34)
            }
            VStack(alignment: .leading, spacing: 1) {
                if window?.isMetered == false {
                    stackedHeader(provider: provider, window: window)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(provider.shortName)
                                .font(.system(.callout, weight: .semibold))
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 2)
                            Text(ReadingText.headline(window, now: date))
                                .font(.system(.callout, weight: .medium).monospacedDigit())
                                .foregroundStyle(headlineColor(window, isLive: provider.isLive, now: date))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(provider.shortName)
                                .font(.system(.footnote, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 2)
                            Text(ReadingText.headline(window, now: date))
                                .font(.system(.footnote, weight: .medium).monospacedDigit())
                                .foregroundStyle(headlineColor(window, isLive: provider.isLive, now: date))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        stackedHeader(provider: provider, window: window)
                    }
                }
                if let note = ReadingText.attention(provider, now: date, lead: window),
                   UsageRanking.limitWarning(for: provider, now: date) != nil || window?.isAwaitingReading(at: date) != true {
                    Text(note).font(.caption2.weight(.semibold))
                        .foregroundStyle(UsageRanking.limitWarning(for: provider, now: date) == nil ? Color.secondary : TokenroomTokens.criticalText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !provider.isLive, let checked = provider.checkedAt ?? provider.fetchedAt {
                    Text("Checked \(RelativeTime.ago(checked, now: date))").font(.caption2).foregroundStyle(.secondary)
                }
                if let window {
                    watchCountdown(window)
                }
            }
        }
        .opacity(provider.isLive ? 1 : 0.7)
        .accessibilityElement(children: .combine)
    }

    private func stackedHeader(provider: RelayProvider, window: RelayWindow?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(provider.shortName)
                .font(.system(.callout, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(ReadingText.headline(window, now: date))
                .font(.system(.callout, weight: .medium).monospacedDigit())
                .foregroundStyle(headlineColor(window, isLive: provider.isLive, now: date))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    @ViewBuilder
    private func watchCountdown(_ window: RelayWindow) -> some View {
        let text = ReadingText.windowCountdown(window, now: date)
        if let separator = text.range(of: " · ") {
            let title = String(text[..<separator.lowerBound])
            let timing = String(text[separator.upperBound...]).replacingOccurrences(of: " ", with: "\u{00A0}")
            ViewThatFits(in: .horizontal) {
                Text("\(title) · \(timing)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(timing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        } else {
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WatchQuotaSummary: View {
    let item: ReadingCache.Item
    let tracks: QuotaTracks
    let date: Date

    var body: some View {
        let style = QuotaStyle(provider: item.provider, tracks: tracks, outerPace: item.pace(for: tracks.outer, now: date),
                               innerPace: item.pace(for: tracks.inner, now: date), date: date)
        let rings = QuotaRings(style: style, side: 46)
            .overlay { ProviderMark(provider: item.provider, size: 16) }
        let name = Text(item.provider.shortName).font(.footnote.weight(.semibold))
        let legend = QuotaLegend(style: style)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                rings
                VStack(alignment: .leading, spacing: 2) {
                    name
                    legend.fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    rings
                    name
                }
                legend
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WatchWeeklySummary: View {
    let item: ReadingCache.Item
    let pair: WeeklyPair
    let tracks: QuotaTracks
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WatchQuotaSummary(item: item, tracks: tracks, date: date)
            WeeklyQuotaLine(pair: pair, tracks: tracks)
            if let reset = pair.full.resetsAt, reset > date {
                Text("\(pair.fullName) resets in \(UsageFacts.countdown(to: reset, now: date))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let caption = item.provider.pendingQuotaCaption(now: date) {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(pair.fullSessions.filter { $0.id != pair.full.id } + pair.additionalLimits) { limit in
                HStack(spacing: 3) {
                    Image(systemName: limit.windowKind == .session ? "hourglass.bottomhalf.filled" : "calendar")
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    Text(limit.displayTitle.replacingOccurrences(of: "Other models", with: "Other")
                        .replacingOccurrences(of: "-hour", with: "h"))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let reset = limit.resetsAt, reset > date {
                        Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                        Text(UsageFacts.countdown(to: reset, now: date)).monospacedDigit()
                            .lineLimit(1).fixedSize()
                    } else {
                        Text("Full").lineLimit(1).fixedSize()
                    }
                }
                .font(.caption2)
                .foregroundStyle(TokenroomTokens.criticalText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ReadingText.limitingSummary(limit, now: date))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct WatchDetailView: View {
    var item: ReadingCache.Item
    var date: Date = .now

    var body: some View {
        let provider = item.provider
        List {
            let shown = provider.sharedXConnections == nil ? provider.leadWindow(now: date, history: item.history) : provider.primaryWindow
            let pair = provider.weeklyPair(now: date)
            let tracks = provider.quotaTracks(now: date)
            if let pair, let tracks {
                WatchWeeklySummary(item: item, pair: pair, tracks: tracks, date: date)
            } else if let tracks, let lead = shown, lead.isMetered {
                VStack(alignment: .leading, spacing: 6) {
                    WatchQuotaSummary(item: item, tracks: tracks, date: date)
                    let title = tracks.contains(lead) ? lead.displayTitle : "\(lead.displayTitle) · \(ReadingText.headline(lead, now: date)) used"
                    Text(title).font(.footnote.weight(.semibold))
                    if let reset = ReadingText.reset(lead, now: date) {
                        Text(reset.capitalizedFirst).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let pace = item.pace(for: lead, now: date), let note = ReadingText.watchPaceNote(pace, now: date) {
                        watchPaceView(note, needsAttention: pace.needsAttention)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            } else if let lead = shown, lead.isMetered {
                let pace = item.pace(for: lead, now: date)
                let resetText = ReadingText.reset(lead, now: date)
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 9) {
                            leadRing(lead, pace: pace, side: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(lead.displayTitle)
                                    .font(.footnote.weight(.semibold))
                                    .fixedSize(horizontal: true, vertical: false)
                                if let resetText {
                                    Text(resetText)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                leadRing(lead, pace: pace, side: 54)
                                Text(lead.displayTitle)
                                    .font(.footnote.weight(.semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let resetText {
                                Text(resetText.capitalizedFirst)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let pace, let note = ReadingText.watchPaceNote(pace, now: date) {
                        watchPaceView(note, needsAttention: pace.needsAttention)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            if let lead = shown, !lead.isMetered {
                let forecast = item.forecast(for: lead, now: date)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ReadingText.headline(lead, now: date))
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(lead.displayTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let forecast {
                        Text(forecast)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                    if let caption = detail(lead, pace: nil) {
                        Text(caption)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            ForEach(provider.quotaWindows.filter { window in
                pair != nil || window.id != shown?.id
            }) { window in
                let pace = window.isMetered ? item.pace(for: window, now: date) : nil
                WindowRow(
                    title: window.displayTitle,
                    headline: ReadingText.headline(window, now: date),
                    usedPercent: window.isMetered ? window.used : nil,
                    isStale: !provider.isLive || window.isAwaitingReading(at: date),
                    paceMark: pace?.elapsedFraction,
                    caption: detail(window, pace: pace),
                    titleFont: .caption,
                    captionFont: .caption2,
                    isAwaitingReading: window.isAwaitingReading(at: date),
                    meterTint: provider.paceTone(for: window, pace: pace, now: date).color()
                )
                .padding(.vertical, 2)
            }
            if let banked = provider.availableBanked(at: date) {
                Text(ReadingText.banked(banked, now: date))
                    .font(.footnote)
            }
            if let extra = provider.extra, let text = ReadingText.extra(extra) {
                Text(text)
                    .font(.footnote)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let plan = provider.plan {
                    Text("Plan · \(plan)")
                        .foregroundStyle(.primary.opacity(0.85))
                }
                if let checked = provider.checkedAt ?? provider.fetchedAt {
                    Text("Checked \(RelativeTime.ago(checked, now: date))")
                }
                Text(item.watchOriginLine)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .listRowBackground(Color.clear)
        }
        .containerBackground(Color(white: 0.08).gradient, for: .navigation)
        .navigationTitle(provider.shortName)
    }

    @ViewBuilder
    private func watchPaceView(_ note: String, needsAttention: Bool) -> some View {
        let tint: Color = needsAttention ? TokenroomTokens.accentText : .secondary
        if let separator = note.range(of: " · ") {
            let first = String(note[..<separator.lowerBound])
            let second = String(note[separator.upperBound...])
            ViewThatFits(in: .horizontal) {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(tint)
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(first)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(second.capitalizedFirst)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption2)
                .foregroundStyle(tint)
            }
        } else {
            Text(note)
                .font(.caption2)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func leadRing(_ lead: RelayWindow, pace: Pace?, side: CGFloat) -> some View {
        UsageRing(used: lead.used, isStale: !item.provider.isLive || lead.isAwaitingReading(at: date),
                  label: ReadingText.headline(lead, now: date), lineWidth: 5.5, paceMark: pace?.elapsedFraction,
                  isAwaitingReading: lead.isAwaitingReading(at: date), tint: item.provider.paceTone(for: lead, pace: pace, now: date).color())
            .frame(width: side, height: side)
    }

    private func detail(_ window: RelayWindow, pace: Pace?) -> String? {
        var parts: [String] = []
        if let reset = ReadingText.reset(window, now: date) {
            parts.append(reset)
        }
        if let note = ReadingText.watchPaceNote(pace, now: date) {
            parts.append(note)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private func headlineColor(_ window: RelayWindow?, isLive: Bool, now: Date = .now) -> Color {
    guard let window, window.isMetered else { return .primary }
    return TokenroomTokens.ink(remaining: 100 - window.used, isStale: !isLive || window.isAwaitingReading(at: now))
}

#if DEBUG
private struct WatchComplicationGallery: View {
    var date: Date
    private var items: [ReadingCache.Item] { SampleData.cache(now: date).items }
    private var entry: ComplicationEntry { ComplicationEntry(date: date, items: items) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ComplicationView(entry: entry, preview: .accessoryCircular).frame(width: 52, height: 52)
                    ComplicationView(entry: ComplicationEntry(date: date, items: items.filter { !($0.provider.primaryWindow?.isMetered ?? true) }), preview: .accessoryCircular).frame(width: 52, height: 52)
                    ComplicationView(entry: entry, preview: .accessoryCorner).frame(width: 52, height: 52)
                }
                ComplicationView(entry: entry, preview: .accessoryRectangular).frame(height: 72)
                ComplicationView(entry: entry, preview: .accessoryInline).lineLimit(1)
                ResetSoonView(item: items.first, windowID: items.first?.provider.primaryWindow?.id)
            }
            .padding(.horizontal, 6)
        }
    }
}

private struct WatchSmartStackGallery: View {
    var date: Date

    private var live: ReadingCache.Item? { SampleData.cache(now: date).items.first }

    private var stale: ReadingCache.Item? {
        guard var item = live else { return nil }
        item.provider.state = "stale"
        item.provider.checkedAt = date.addingTimeInterval(-2 * 3600)
        return item
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                card(ResetSoonView(item: live, windowID: live?.provider.primaryWindow?.id))
                card(ResetSoonView(item: live, windowID: live?.provider.primaryWindow?.id, isSample: true))
                card(ResetSoonView(item: stale, windowID: stale?.provider.primaryWindow?.id))
                card(ResetSoonView(item: live, windowID: "missing"))
            }
            .padding(.horizontal, 6)
        }
    }

    private func card(_ view: ResetSoonView) -> some View {
        view
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(8)
            .background(.gray.opacity(0.25), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
#endif
