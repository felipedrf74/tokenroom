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
        } else if UserDefaults.standard.bool(forKey: "TokenroomComplicationsTinted") {
            WatchComplicationTintedGallery(date: date)
        } else if UserDefaults.standard.bool(forKey: "TokenroomComplicationsEdge") {
            WatchComplicationEdgeGallery(date: date)
        } else if UserDefaults.standard.bool(forKey: "TokenroomWatchCompact") {
            list.frame(width: 162)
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
            .toolbar {
                if !items.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            Task { await store.refresh(force: true) }
                        } label: {
                            if store.isRefreshing {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .accessibilityLabel(store.isRefreshing ? "Refreshing" : "Refresh")
                        .disabled(store.isRefreshing)
                    }
                }
            }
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
            WatchWeeklySummary(item: item, pair: pair, tracks: tracks, date: date, compact: true)
        } else if let window, window.isMetered, let tracks {
            let presentation = WatchPairedRowPresentation(provider: provider, window: window, tracks: tracks, date: date)
            WatchQuotaSummary(
                item: item,
                tracks: presentation.tracks,
                date: date,
                headerTitle: provider.shortName,
                headerMeta: presentation.headerMeta,
                headerMetaAccessibilityLabel: presentation.headerMetaAccessibilityLabel,
                headerMetaColor: pairedMetaColor(presentation.headerMetaTone)
            )
            .accessibilityElement(children: .combine)
        } else {
            standardRow(provider: provider, window: window)
        }
    }

    private func pairedMetaColor(_ tone: WatchPairedRowPresentation.MetaTone) -> Color {
        switch tone {
        case .secondary: .secondary
        case .critical: TokenroomTokens.criticalText
        case .primary: .primary
        }
    }

    private func standardRow(provider: RelayProvider, window: RelayWindow?) -> some View {
        let presentation = WatchStandardRowPresentation(provider: provider, window: window, date: date)
        return HStack(spacing: 7) {
            if let window, window.isMetered {
                let pace = item.pace(for: window, now: date)
                UsageRing(used: window.used, isStale: !provider.isLive || window.isAwaitingReading(at: date), label: "",
                          lineWidth: 3.5,
                          paceMark: pace?.elapsedFraction,
                          isAwaitingReading: window.isAwaitingReading(at: date), tint: provider.paceTone(for: window, pace: pace, now: date).color())
                    .frame(width: 38, height: 38)
                    .overlay { ProviderMark(provider: provider, size: 17) }
            } else {
                ProviderMark(provider: provider, size: 32)
            }
            VStack(alignment: .leading, spacing: 1) {
                if window?.isMetered == false {
                    stackedHeader(provider: provider, window: window)
                    if let window {
                        Text(window.displayTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(WatchStandardRowPresentation.subtitleLineLimit)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(provider.shortName)
                                .font(.system(.callout, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 2)
                            HeadlineValue(ReadingText.headline(window, now: date), size: 16, weight: .semibold, design: .rounded)
                                .foregroundStyle(headlineColor(window, isLive: provider.isLive, now: date))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(provider.shortName)
                                .font(.system(.footnote, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                            Spacer(minLength: 2)
                            HeadlineValue(ReadingText.headline(window, now: date), size: 14, weight: .semibold, design: .rounded)
                                .foregroundStyle(headlineColor(window, isLive: provider.isLive, now: date))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    if let warning = UsageRanking.limitWarning(for: provider, now: date) {
                        Text(warning)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(TokenroomTokens.criticalText)
                            .lineLimit(WatchStandardRowPresentation.subtitleLineLimit)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let window {
                        Text(window.displayTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(WatchStandardRowPresentation.subtitleLineLimit)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let status = presentation.statusText {
                    Text(status)
                        .font(presentation.isResetText ? .caption2.monospacedDigit() : .caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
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
                .font(.system(.callout, design: .rounded, weight: .semibold).monospacedDigit())
                .foregroundStyle(headlineColor(window, isLive: provider.isLive, now: date))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

private struct WatchQuotaSummary: View {
    let item: ReadingCache.Item
    let tracks: QuotaTracks
    let date: Date
    var headerTitle: String? = nil
    var headerTitleColor: Color = .primary
    var headerMeta: String? = nil
    var headerMetaAccessibilityLabel: String? = nil
    var headerMetaColor: Color = .secondary

    var body: some View {
        let style = QuotaStyle(provider: item.provider, tracks: tracks, outerPace: item.pace(for: tracks.outer, now: date),
                               innerPace: item.pace(for: tracks.inner, now: date), date: date)
        let title = headerTitle ?? item.provider.shortName
        let legend = QuotaLegend(style: style)
        ViewThatFits(in: .horizontal) {
            row(style: style, ringSide: 48, iconSize: 14, spacing: 7, title: title, legend: legend, compactLegend: false)
            row(style: style, ringSide: 42, iconSize: 13, spacing: 5, title: title, legend: legend, compactLegend: true)
        }
    }

    private func row(style: QuotaStyle, ringSide: CGFloat, iconSize: CGFloat, spacing: CGFloat, title: String, legend: QuotaLegend, compactLegend: Bool) -> some View {
        HStack(spacing: spacing) {
            QuotaRings(style: style, side: ringSide)
                .overlay { ProviderMark(provider: item.provider, size: iconSize) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(headerTitleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if let headerMeta {
                        Spacer(minLength: 2)
                        Text(headerMeta)
                            .font(.caption2.monospacedDigit())
                            .fontWeight(headerMetaColor == .secondary ? .regular : .semibold)
                            .foregroundStyle(headerMetaColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .fixedSize(horizontal: !compactLegend, vertical: false)
                            .accessibilityLabel(headerMetaAccessibilityLabel ?? headerMeta)
                    }
                }
                if compactLegend {
                    VStack(alignment: .leading, spacing: 3) {
                        compactLegendRow(style: style, window: tracks.outer, outer: true)
                        compactLegendRow(style: style, window: tracks.inner, outer: false)
                    }
                    .font(.system(size: 11.5))
                } else {
                    legend.fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private func compactLegendRow(style: QuotaStyle, window: RelayWindow, outer: Bool) -> some View {
        let amount = ReadingText.usedPercentText(window) + "%"
        return HStack(spacing: 3) {
            Circle()
                .strokeBorder(style.tone(for: window).color(), lineWidth: outer ? 1.8 : 2.6)
                .frame(width: outer ? 7 : 5.5, height: outer ? 7 : 5.5)
                .frame(width: 7)
            Text(tracks.title(for: window))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Spacer(minLength: 2)
            Text(amount)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(TokenroomTokens.ink(remaining: 100 - window.used, isStale: false))
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(style.tone(for: window).warning)
        .accessibilityLabel(window.used >= 100 ? "\(window.displayTitle) 0% left" : "\(window.displayTitle) \(amount) used")
    }
}

private struct WatchWeeklySummary: View {
    let item: ReadingCache.Item
    let pair: WeeklyPair
    let tracks: QuotaTracks
    let date: Date
    var compact = false

    var body: some View {
        if compact {
            compactBody
        } else {
            detailBody
        }
    }

    private var compactBody: some View {
        let style = QuotaStyle(provider: item.provider, tracks: tracks, outerPace: item.pace(for: tracks.outer, now: date),
                               innerPace: item.pace(for: tracks.inner, now: date), date: date)
        let resetWindow = pair.blockedSession ?? pair.full
        let extraCount = pair.fullSessions.filter { $0.id != pair.full.id }.count + pair.additionalLimits.count
        let fullLabel = extraCount > 0 ? "\(pair.fullName) +\(extraCount) full" : "\(pair.fullName) full"
        let balanceTitle = tracks.title(for: pair.other)
        let balanceName = pair.hasBlockedBalance ? Text("\(balanceTitle) \(Image(systemName: "lock.fill"))") : Text(balanceTitle)
        return HStack(spacing: 7) {
            QuotaRings(style: style, side: 46)
                .overlay { ProviderMark(provider: item.provider, size: 14) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(item.provider.shortName)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 2)
                    if let reset = resetWindow.resetsAt, reset > date {
                        Text(UsageFacts.countdown(to: reset, now: date))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    balanceName
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(pair.leftText)
                        .foregroundStyle(TokenroomTokens.ink(remaining: 100 - pair.other.used, isStale: false))
                        .fixedSize()
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                Text(fullLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(TokenroomTokens.criticalText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.provider.name), \(pair.weeklyDescription)")
    }

    private var detailBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            WatchQuotaSummary(
                item: item,
                tracks: tracks,
                date: date,
                headerTitle: "\(pair.fullName) full",
                headerTitleColor: TokenroomTokens.criticalText
            )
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
                        .replacingOccurrences(of: " weekly", with: "")
                        .replacingOccurrences(of: "-hour", with: "h"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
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
                let resolvedTracks = WatchPairedRowPresentation.promotedTracks(provider: provider, window: lead, tracks: tracks, date: date)
                let remaining = "\(WeeklyPair.remainingPercent(used: lead.used)) \(ReadingText.remainingLabel(isLive: provider.isLive))"
                VStack(alignment: .leading, spacing: 6) {
                    WatchQuotaSummary(
                        item: item,
                        tracks: resolvedTracks,
                        date: date,
                        headerTitle: lead.isAwaitingReading(at: date) ? lead.displayTitle : remaining,
                        headerTitleColor: lead.isAwaitingReading(at: date) ? .secondary : headlineColor(lead, isLive: provider.isLive, now: date)
                    )
                    if !resolvedTracks.contains(lead) {
                        Text("\(lead.displayTitle) · \(ReadingText.headline(lead, now: date)) used")
                            .font(.footnote.weight(.semibold))
                    }
                    if let reset = ReadingText.reset(lead, now: date) {
                        Text("\(lead.displayTitle) · \(reset)").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let pace = item.pace(for: lead, now: date), let note = ReadingText.watchPaceNote(pace, now: date) {
                        watchPaceView(note, concern: pace.concern)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            } else if let lead = shown, lead.isMetered {
                let pace = item.pace(for: lead, now: date)
                let resetText = ReadingText.reset(lead, now: date)?.capitalizedFirst
                let remaining = lead.isAwaitingReading(at: date)
                    ? nil
                    : "\(WeeklyPair.remainingPercent(used: lead.used)) \(ReadingText.remainingLabel(isLive: provider.isLive))"
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 9) {
                        leadRing(lead, pace: pace, side: 54)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lead.displayTitle)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                                .fixedSize(horizontal: false, vertical: true)
                            if let remaining {
                                Text(remaining)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(provider.isLive ? headlineColor(lead, isLive: true, now: date) : .secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let resetText {
                                Text(resetText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                        }
                    }
                    if let pace, let note = ReadingText.watchPaceNote(pace, now: date) {
                        watchPaceView(note, concern: pace.concern)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            if !provider.isLive, let message = provider.message, !message.isEmpty, !message.hasPrefix("Last successful check") {
                Label(message, systemImage: provider.state == "expired" ? "key.slash" : "clock.badge.exclamationmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let lead = shown, !lead.isMetered {
                let forecast = item.forecast(for: lead, now: date)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ReadingText.headline(lead, now: date))
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .foregroundStyle(headlineColor(lead, isLive: provider.isLive, now: date))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(lead.displayTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let status = WatchStandardRowPresentation.staleStatus(provider: provider, date: date) {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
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
        .navigationTitle(provider.shortName)
    }

    @ViewBuilder
    private func watchPaceView(_ note: String, concern: Pace.Severity) -> some View {
        let tint = PaceStyle.color(concern)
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
    guard let window else { return .primary }
    guard window.isMetered else { return isLive ? .primary : .secondary }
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
                ResetSoonView(item: items.first, windowID: items.first?.provider.primaryWindow?.id, date: date)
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

    private var individuallyStale: ReadingCache.Item? {
        guard var item = live, !item.provider.windows.isEmpty else { return nil }
        item.provider.windows[0].observedAt = date.addingTimeInterval(-2 * 3600)
        return item
    }

    private var awaiting: ReadingCache.Item? {
        guard var item = live, !item.provider.windows.isEmpty else { return nil }
        item.provider.windows[0].resetsAt = date.addingTimeInterval(-60)
        return item
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                card(ResetSoonView(item: live, windowID: live?.provider.primaryWindow?.id, date: date))
                card(ResetSoonView(item: live, windowID: live?.provider.primaryWindow?.id, date: date, isSample: true))
                card(ResetSoonView(item: stale, windowID: stale?.provider.primaryWindow?.id, date: date))
                card(ResetSoonView(item: individuallyStale, windowID: individuallyStale?.provider.primaryWindow?.id, date: date))
                card(ResetSoonView(item: awaiting, windowID: awaiting?.provider.primaryWindow?.id, date: date))
                card(ResetSoonView(item: live, windowID: "missing", date: date))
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

private struct WatchComplicationTintedGallery: View {
    var date: Date
    private var items: [ReadingCache.Item] { SampleData.cache(now: date).items }
    private var entry: ComplicationEntry { ComplicationEntry(date: date, items: items) }
    private var sampleEntry: ComplicationEntry { ComplicationEntry(date: date, items: items, isSample: true) }
    private var twoRowEntry: ComplicationEntry { ComplicationEntry(date: date, items: Array(items.prefix(2))) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ComplicationView(entry: entry, preview: .accessoryCircular, previewRenderingMode: .accented).frame(width: 52, height: 52)
                    ComplicationView(entry: sampleEntry, preview: .accessoryCircular, previewRenderingMode: .accented).frame(width: 52, height: 52)
                    ComplicationView(entry: entry, preview: .accessoryCorner, previewRenderingMode: .accented).frame(width: 52, height: 52)
                }
                ComplicationView(entry: entry, preview: .accessoryRectangular, previewRenderingMode: .accented).frame(height: 72)
                ComplicationView(entry: twoRowEntry, preview: .accessoryRectangular, previewRenderingMode: .accented).frame(height: 72)
                ComplicationView(entry: entry, preview: .accessoryInline, previewRenderingMode: .accented).lineLimit(1)
                ResetSoonView(item: items.first, windowID: items.first?.provider.primaryWindow?.id, date: date, previewRenderingMode: .accented)
                    .padding(8)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .foregroundStyle(Color.orange)
            .tint(Color.orange)
            .colorMultiply(Color.orange)
            .padding(.horizontal, 6)
        }
    }
}

private struct WatchComplicationEdgeGallery: View {
    var date: Date
    private var states: [ReadingCache.Item] { WatchStore.statesScenarioCache(now: date).items }
    private var sample: [ReadingCache.Item] { SampleData.cache(now: date).items }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ComplicationView(entry: ComplicationEntry(date: date, items: sample, isSample: true), preview: .accessoryCircular).frame(width: 52, height: 52)
                    ComplicationView(entry: ComplicationEntry(date: date, items: Array(states.prefix(1))), preview: .accessoryCircular).frame(width: 52, height: 52)
                    ComplicationView(entry: ComplicationEntry(date: date, items: states.filter { $0.id == Provider.openai.rawValue }), preview: .accessoryCircular).frame(width: 52, height: 52)
                }
                ComplicationView(entry: ComplicationEntry(date: date, items: Array(sample.prefix(2))), preview: .accessoryRectangular).frame(height: 72)
                ComplicationView(entry: ComplicationEntry(date: date, items: [states[3], states[4], states[1]]), preview: .accessoryRectangular).frame(height: 72)
                ComplicationView(entry: ComplicationEntry(date: date, items: Array(states.prefix(3))), preview: .accessoryRectangular).frame(height: 72)
                VStack(alignment: .leading, spacing: 8) {
                    ComplicationView(entry: ComplicationEntry(date: date, items: Array(sample.prefix(3))), preview: .accessoryRectangular).frame(width: 148, height: 68)
                    ResetSoonView(item: sample.first, windowID: sample.first?.provider.primaryWindow?.id, date: date)
                        .frame(width: 148, alignment: .leading)
                }
            }
            .padding(.horizontal, 6)
        }
    }
}
#endif
