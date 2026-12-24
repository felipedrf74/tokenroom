import SwiftUI
import WidgetKit

struct UsageWidgetView: View {
    var entry: ReadingsEntry
    @Environment(\.widgetFamily) private var systemFamily
    @Environment(\.widgetPreviewStyle) private var preview

    private var family: WidgetFamily {
        preview?.family ?? systemFamily
    }

    var body: some View {
        content
            .dynamicTypeSize(...Self.maxDynamicTypeSize(for: family))
            .redacted(reason: entry.isPlaceholder ? .placeholder : [])
            .containerBackground(isAccessory ? AnyShapeStyle(.clear) : AnyShapeStyle(.background), for: .widget)
    }

    private var isAccessory: Bool {
        Self.isAccessoryFamily(family)
    }

    nonisolated static func isAccessoryFamily(_ family: WidgetFamily) -> Bool {
        [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(family)
    }

    nonisolated static func maxDynamicTypeSize(for family: WidgetFamily) -> DynamicTypeSize {
        isAccessoryFamily(family) ? .xxxLarge : .xLarge
    }

    nonisolated static func rows(in family: WidgetFamily) -> Int {
        switch family {
        case .systemMedium: 4
        case .systemLarge: 8
        case .accessoryRectangular, .accessoryInline: 3
        default: 1
        }
    }

    nonisolated static func drawsHistory(in family: WidgetFamily, style: WidgetStyleOption = .recommended) -> Bool {
        switch family {
        case .systemLarge: true
        case .systemMedium: style.usesTiles(isSmall: false)
        default: false
        }
    }

    nonisolated static func routeURL(for item: ReadingCache.Item, at date: Date) -> URL {
        if item.provider.sharedXConnections != nil {
            return DeepLink.provider(item.provider.usageRoute).url
        }
        let lead = item.provider.leadWindow(now: date, history: item.history)
        return DeepLink.provider(item.provider.usageRoute(for: lead?.id)).url
    }

    nonisolated static let phonePlanIDs: Set<String> = Set([Provider.openai, .grok, .cursor, .grokBot].map(\.rawValue))

    nonisolated static func opensAppToRefresh(_ items: some Sequence<ReadingCache.Item>) -> Bool {
        items.contains { $0.resolvedOrigin == .thisPhone && phonePlanIDs.contains($0.provider.id) }
    }

    nonisolated static func refreshActionSymbol(opensApp: Bool) -> String {
        opensApp ? "arrow.up.forward.app" : "arrow.clockwise"
    }

    struct CompactPairedTileLayout: Equatable, Sendable {
        let showsLimitHeader: Bool
        let limitTitle: String?
        let resetWindowID: String?
        let extraTitle: String?
    }

    nonisolated static func compactPairedTileLayout(for reading: RowReading) -> CompactPairedTileLayout? {
        guard reading.pair != nil, let window = reading.window else { return nil }
        return CompactPairedTileLayout(
            showsLimitHeader: true,
            limitTitle: reading.limitTitle,
            resetWindowID: window.id,
            extraTitle: reading.compactExtraTitle
        )
    }

    @ViewBuilder
    private var content: some View {
        if let first = entry.items.first {
            switch family {
            case .systemMedium:
                if entry.style.usesTiles(isSmall: false) {
                    TilesWidget(entry: entry, count: Self.rows(in: .systemMedium), showsSecond: false)
                } else {
                    ListWidget(entry: entry, count: Self.rows(in: .systemMedium), showsHistory: false)
                }
            case .systemLarge:
                if entry.style.usesTiles(isSmall: false) {
                    TilesWidget(entry: entry, count: Self.rows(in: .systemLarge), showsSecond: true)
                } else {
                    ListWidget(entry: entry, count: Self.rows(in: .systemLarge), showsHistory: true)
                }
            case .accessoryCircular:
                CircularWidget(item: first, isSample: entry.isSample, date: entry.date)
            case .accessoryRectangular:
                RectangularWidget(items: Array(entry.items.prefix(Self.rows(in: .accessoryRectangular))), date: entry.date, isSample: entry.isSample)
            case .accessoryInline:
                InlineWidget(items: Array(entry.items.prefix(Self.rows(in: .accessoryInline))), isSample: entry.isSample, date: entry.date)
                    .widgetURL(Self.routeURL(for: first, at: entry.date))
            default:
                SmallWidget(entry: entry, item: first, showsSecond: entry.style.usesTiles(isSmall: true))
            }
        } else {
            EmptyWidget(isAccessory: isAccessory, provider: entry.unavailableProvider, allHidden: entry.allHidden)
        }
    }
}

struct RowReading {
    var provider: RelayProvider
    var window: RelayWindow?
    var pace: Double?
    var tone: PaceTone
    var isAwaiting: Bool
    var limitReached: Bool
    var pair: WeeklyPair?
    var pendingCaption: String?

    init(_ item: ReadingCache.Item, date: Date) {
        provider = item.provider
        let lead = provider.leadWindow(now: date, history: item.history)
        window = lead
        isAwaiting = lead?.isAwaitingReading(at: date) == true
        limitReached = item.provider.isLive && !isAwaiting && lead.map {
            $0.isMetered && $0.used >= 100 && !item.provider.isIndividuallyStale($0, now: date)
        } == true
        pair = item.provider.weeklyPair(now: date)
        pendingCaption = pair == nil ? nil : item.provider.pendingQuotaCaption(now: date)
        let forecast = lead.flatMap { item.pace(for: $0, now: date) }
        pace = forecast?.elapsedFraction
        tone = lead.map { item.provider.paceTone(for: $0, pace: forecast, now: date) } ?? .unavailable
    }

    var isFaded: Bool { !provider.isLive || isAwaiting }

    var limitTitle: String {
        guard let window else { return "" }
        return pair == nil ? window.displayTitle : Self.shortTitle(window)
    }

    static func shortTitle(_ window: RelayWindow) -> String {
        window.displayTitle.replacingOccurrences(of: "Other models", with: "Other")
            .replacingOccurrences(of: "-hour", with: "h")
    }

    var additionalLimit: RelayWindow? {
        guard let pair else { return nil }
        if pair.full.id != window?.id { return pair.full }
        return pair.fullSessions.first { $0.id != window?.id } ?? pair.additionalLimits.first
    }

    var compactExtraTitle: String? {
        guard let extra = additionalLimit else { return nil }
        if extra.windowKind == .session, extra.id == "session" { return WeeklyPair.duration(extra) }
        return Self.shortTitle(extra).replacingOccurrences(of: " weekly", with: "")
    }

    func secondaryWindow(date: Date) -> RelayWindow? {
        guard let window, provider.isLive, !isAwaiting else { return nil }
        if let additionalLimit { return additionalLimit }
        let second = provider.secondWindow(lead: window, now: date)
        guard let pair, second?.id == pair.other.id || second?.id == pair.full.id else { return second }
        return provider.windows.first {
            $0.id != window.id && $0.isMetered && $0.windowKind == .session
                && !$0.isAwaitingReading(at: date) && !provider.isIndividuallyStale($0, now: date)
        }
    }

    func attention(at date: Date) -> String? {
        if let pair { return pair.additionalWarning ?? pendingCaption }
        return ReadingText.attention(provider, now: date, lead: window)
    }

    func checkDescription(at date: Date) -> String {
        let age = RelativeTime.ago(provider.checkedAt ?? provider.fetchedAt, now: date)
        let note = pair == nil ? attention(at: date) : pendingCaption
        return ["Last successful check \(age)", provider.isLive ? nil : "stale", note].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct PendingQuotaLine: View {
    let caption: String

    var body: some View {
        Text(caption)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .accessibilityHidden(true)
    }
}

private struct CompactBalance: View {
    let pair: WeeklyPair
    var provider: RelayProvider?
    let extraTitle: String?

    var body: some View {
        let model = Text(pair.balanceTitle).foregroundStyle(.secondary)
        let lock = pair.hasBlockedBalance ? Text(" \(Image(systemName: "lock.fill"))") : Text("")
        let value = Text(pair.leftText).fontWeight(.semibold)
            .foregroundStyle(TokenroomTokens.ink(remaining: 100 - pair.other.used, isStale: false))
        let extra = extraTitle.map {
            Text("  ⊘\($0)").foregroundStyle(TokenroomTokens.criticalText)
        } ?? Text("")
        let label = Text("\(model)\(lock) \(value)\(extra)")
        ViewThatFits(in: .horizontal) {
            if let provider {
                let name = Text(provider.shortName).fontWeight(.semibold)
                let monogram = Text(provider.monogram).fontWeight(.semibold)
                Text("\(name)  \(label)").font(.caption2.monospacedDigit())
                Text("\(name)  \(label)").font(.system(size: 10).monospacedDigit())
                Text("\(monogram)  \(label)").font(.system(size: 10).monospacedDigit())
            }
            label.font(.caption2.monospacedDigit())
            label.font(.system(size: 10).monospacedDigit())
            label.font(.system(size: 9).monospacedDigit()).minimumScaleFactor(0.88)
        }
        .lineLimit(1)
    }
}

private struct ModelBalance: View {
    let pair: WeeklyPair
    let pendingCaption: String?

    var body: some View {
        HStack(spacing: 3) {
            Text(pair.balanceTitle)
                .foregroundStyle(.secondary)
            if pair.hasBlockedBalance {
                Image(systemName: "lock.fill")
            }
            Text(pair.leftText)
                .fontWeight(.semibold)
                .foregroundStyle(TokenroomTokens.ink(remaining: 100 - pair.other.used, isStale: false))
                .fixedSize()
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pair.weeklyDescription)
        .accessibilityValue(pendingCaption ?? "")
    }
}

private struct RowStatus: View {
    var reading: RowReading
    var date: Date

    var body: some View {
        let fullPool = reading.limitReached && reading.window?.windowKind == .pool
        if reading.pair != nil || fullPool, let reset = reading.window?.resetsAt, reset > date {
            HStack(spacing: 2) {
                Image(systemName: "arrow.clockwise").accessibilityLabel("Resets in")
                ResetCountdown(resetsAt: reset, date: date)
            }
        } else if reading.limitReached {
            Text("Limit reached")
                .fontWeight(.semibold)
                .foregroundStyle(TokenroomTokens.criticalText)
        } else if reading.isAwaiting {
            Text("Reset")
        } else if !reading.provider.isLive {
            Text("Stale")
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
        } else if let resetsAt = reading.window?.resetsAt, resetsAt > date {
            ResetCountdown(resetsAt: resetsAt, date: date)
        }
    }
}

private struct WidgetHeader: View {
    var entry: ReadingsEntry
    var shown: Int

    var body: some View {
        let stale = entry.items.prefix(shown).filter { !$0.provider.isLive }.count
        let hidden = entry.limitReached(beyond: shown)
        let hasSuffix = hidden != nil || stale > 0 || entry.items.count > shown
        HStack(spacing: 4) {
            if entry.isSample {
                SampleTag()
            } else if let checked = entry.checkedAt(first: shown) {
                let clock = Self.time(checked, now: entry.date)
                Text(hasSuffix ? clock : "Updated \(clock)")
                    .fixedSize()
                    .accessibilityLabel("Updated \(clock)")
            } else {
                Text("Usage")
            }
            if let hidden {
                Text("· \(hidden.provider.shortName) limit reached")
                    .fontWeight(.semibold)
                    .foregroundStyle(TokenroomTokens.criticalText)
                    .minimumScaleFactor(0.85)
                    .accessibilityLabel("\(hidden.provider.name) limit reached")
            } else if stale > 0 {
                Text("· \(stale) stale")
            } else if entry.items.count > shown {
                Text("· +\(entry.items.count - shown) more")
            }
            Spacer(minLength: 4)
            if !entry.isSample, UsageWidgetView.opensAppToRefresh(entry.items.prefix(shown)) {
                Link(destination: DeepLink.usage.url) {
                    Image(systemName: UsageWidgetView.refreshActionSymbol(opensApp: true))
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Open Tokenroom to refresh")
            } else {
                Button(intent: RefreshReadingsIntent()) {
                    Image(systemName: UsageWidgetView.refreshActionSymbol(opensApp: false))
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh")
            }
        }
        .font(.caption2)
        .lineLimit(1)
        .foregroundStyle(.secondary)
    }

    static func time(_ checked: Date, now: Date) -> String {
        Calendar.current.isDate(checked, inSameDayAs: now)
            ? checked.formatted(date: .omitted, time: .shortened)
            : checked.formatted(.dateTime.month(.abbreviated).day())
    }
}

private struct AdditionalLimit: View {
    let window: RelayWindow
    let date: Date

    var body: some View {
        HStack(spacing: 3) {
            Text(RowReading.shortTitle(window).replacingOccurrences(of: " weekly", with: "")).minimumScaleFactor(0.8)
            Text("full").foregroundStyle(TokenroomTokens.criticalText).fixedSize()
            if let reset = window.resetsAt, reset > date {
                Image(systemName: "arrow.clockwise").accessibilityLabel("Resets in")
                ResetCountdown(resetsAt: reset, date: date).fixedSize()
            }
        }
        .lineLimit(1)
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

private struct SecondWindowLine: View {
    var window: RelayWindow
    var isStale: Bool
    var tone: PaceTone
    var pairedAt: Date? = nil

    var body: some View {
        if let pairedAt, window.used >= 100 {
            AdditionalLimit(window: window, date: pairedAt)
        } else {
            HStack(spacing: 5) {
                Text(pairedAt == nil ? window.displayTitle : RowReading.shortTitle(window))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(1)
                    .accessibilityLabel(window.displayTitle)
                WidgetMeter(used: window.used, isStale: isStale, tone: tone, height: 3)
                    .frame(minWidth: 12)
                Text("\(ReadingText.usedPercentText(window))%")
                    .lineLimit(1).fixedSize()
                    .accessibilityValue(tone.warning)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct SmallWidget: View {
    var entry: ReadingsEntry
    var item: ReadingCache.Item
    var showsSecond: Bool

    var body: some View {
        let reading = RowReading(item, date: entry.date)
        let provider = reading.provider
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                if provider.name != provider.shortName {
                    header(provider, name: provider.name)
                }
                header(provider, name: provider.shortName)
            }
            Spacer(minLength: 0)
            single(reading)
            if provider.isLive, !entry.isSample, let checked = entry.checkedAt(first: 1) {
                Text("Updated \(WidgetHeader.time(checked, now: entry.date))")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .widgetURL(UsageWidgetView.routeURL(for: item, at: entry.date))
    }

    private func single(_ reading: RowReading) -> some View {
        let provider = reading.provider
        let window = reading.window
        let second = showsSecond ? reading.secondaryWindow(date: entry.date) : reading.additionalLimit
        return Group {
            HeadlineValue(ReadingText.headline(window, now: entry.date), size: 34, weight: .semibold, design: .rounded)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(headlineStyle(window, isLive: provider.isLive))
                .widgetAccentable()
            if let window {
                if window.isMetered {
                    WidgetMeter(used: window.used, isStale: reading.isFaded, pace: reading.pace, tone: reading.tone, isAwaitingReading: reading.isAwaiting)
                }
                if second != nil || reading.pair != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(reading.limitTitle)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Spacer(minLength: 2)
                        RowStatus(reading: reading, date: entry.date)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if let pair = reading.pair {
                        ModelBalance(pair: pair, pendingCaption: reading.pendingCaption)
                        if let second {
                            SecondWindowLine(window: second, isStale: false, tone: item.widgetTone(second, at: entry.date), pairedAt: entry.date)
                        } else if let caption = reading.pendingCaption {
                            PendingQuotaLine(caption: caption)
                        }
                    } else if let second {
                        SecondWindowLine(window: second, isStale: false, tone: item.widgetTone(second, at: entry.date))
                    }
                } else {
                    Text(reading.limitTitle)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    ResetText(window: window, date: entry.date)
                }
            }
            if second == nil && reading.pair == nil {
                if let note = ReadingText.attention(provider, now: entry.date, lead: window),
                   UsageRanking.limitWarning(for: provider, now: entry.date) != nil || !reading.isAwaiting {
                    Text(note).font(.caption2.weight(.semibold))
                        .foregroundStyle(UsageRanking.limitWarning(for: provider, now: entry.date) == nil ? Color.secondary : TokenroomTokens.criticalText).lineLimit(2)
                }
                if !provider.isLive {
                    Text("Stale · checked \(RelativeTime.ago(provider.checkedAt ?? provider.fetchedAt, now: entry.date))")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private func header(_ provider: RelayProvider, name: String) -> some View {
        HStack(spacing: 6) {
            ProviderMark(provider: provider, size: 20)
            Text(name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            if entry.isSample {
                SampleTag()
            }
        }
    }
}

private struct ListWidget: View {
    var entry: ReadingsEntry
    var count: Int
    var showsHistory: Bool

    var body: some View {
        let rows = Array(entry.items.prefix(count))
        let roomy = rows.count <= (showsHistory ? 5 : 2)
        let charted = showsHistory && rows.count <= 3
        let history = showsHistory && rows.contains { item in
            item.provider.leadWindow(now: entry.date, history: item.history).flatMap { item.history[$0.id] }?.isEmpty == false
        }
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(entry: entry, shown: count)
                .padding(.bottom, roomy ? 4 : 3)
            ForEach(rows) { item in
                Link(destination: UsageWidgetView.routeURL(for: item, at: entry.date)) {
                    ListRow(item: item, date: entry.date, showsHistory: history && !charted, roomy: roomy, isLarge: showsHistory, charted: charted)
                        .frame(maxHeight: roomy && showsHistory && !charted ? 76 : .infinity)
                }
                .foregroundStyle(.primary)
            }
            if roomy, showsHistory, !charted {
                Spacer(minLength: 0)
            }
        }
    }
}

private struct ListRow: View {
    var item: ReadingCache.Item
    var date: Date
    var showsHistory: Bool
    var roomy: Bool
    var isLarge: Bool
    var charted = false

    var body: some View {
        let reading = RowReading(item, date: date)
        let provider = reading.provider
        HStack(alignment: charted ? .top : .center, spacing: 8) {
            ProviderMark(provider: provider, size: roomy ? 24 : 18)
            VStack(alignment: .leading, spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    if provider.name != provider.shortName {
                        line(reading, name: provider.name)
                    }
                    line(reading, name: provider.shortName)
                }
                if let window = reading.window, window.isMetered {
                    WidgetMeter(used: window.used, isStale: reading.isFaded, pace: reading.pace, tone: reading.tone, height: roomy ? 6 : 5, isAwaitingReading: reading.isAwaiting)
                }
                if roomy, let window = reading.window {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(reading.limitTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                        if reading.pair == nil { Spacer(minLength: 2) }
                        status(reading)
                        if let pair = reading.pair {
                            Spacer(minLength: 2)
                            ModelBalance(pair: pair, pendingCaption: reading.pendingCaption)
                        }
                    }
                    let second = isLarge ? reading.secondaryWindow(date: date) : nil
                    if let second {
                        SecondWindowLine(window: second, isStale: false, tone: item.widgetTone(second, at: date), pairedAt: reading.pair == nil ? nil : date)
                    } else if isLarge, let caption = reading.pendingCaption {
                        PendingQuotaLine(caption: caption)
                    }
                    if charted, let series = item.history[window.id], !series.isEmpty {
                        Sparkline(history: series, lineWidth: 1.5, level: reading.tone.historyColor(for: window, history: series))
                            .frame(maxWidth: .infinity, minHeight: 14, maxHeight: 84)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        Text(second == nil ? "Last 7 days" : "\(window.displayTitle), last 7 days")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            if showsHistory {
                Group {
                    if let window = reading.window, let series = item.history[window.id], !series.isEmpty {
                        Sparkline(history: series, lineWidth: 1, level: reading.tone.historyColor(for: window, history: series))
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 44, height: 22)
            }
        }
        .opacity(provider.isLive ? 1 : 0.8)
    }

    private func line(_ reading: RowReading, name: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: !roomy && reading.pair != nil ? 3 : 5) {
            if !roomy, let pair = reading.pair, let window = reading.window {
                let title = window.windowKind == .session ? WeeklyPair.duration(window) : reading.limitTitle.replacingOccurrences(of: " weekly", with: "")
                CompactBalance(pair: pair, provider: reading.provider, extraTitle: reading.compactExtraTitle)
                    .layoutPriority(1)
                    .accessibilityLabel("\(reading.provider.name), \(pair.weeklyDescription)")
                    .accessibilityValue(reading.pendingCaption ?? "")
                Spacer(minLength: 0)
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.secondary)
                    .layoutPriority(2)
            } else {
                Text(name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(2)
                if roomy, !isLarge, let extra = reading.additionalLimit {
                    AdditionalLimit(window: extra, date: date)
                } else if !roomy, reading.window != nil {
                    Text(reading.limitTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if roomy || reading.pair == nil { Spacer(minLength: 2) }
            if !roomy {
                status(reading)
                    .layoutPriority(1)
            }
            HeadlineValue(ReadingText.headline(reading.window, now: date), size: roomy ? 20 : 15, weight: .semibold, design: .rounded)
                .foregroundStyle(headlineStyle(reading.window, isLive: reading.provider.isLive))
                .widgetAccentable()
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, roomy ? 0 : (reading.pair != nil ? 4 : 5))
                .frame(minWidth: roomy ? 44 : 42, alignment: .trailing)
                .layoutPriority(3)
        }
    }

    private func status(_ reading: RowReading) -> some View {
        RowStatus(reading: reading, date: date)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }
}

private struct TilesWidget: View {
    var entry: ReadingsEntry
    var count: Int
    var showsSecond: Bool

    var body: some View {
        let items = Array(entry.items.prefix(count))
        let rows = stride(from: 0, to: items.count, by: 2).map { Array(items[$0..<min($0 + 2, items.count)]) }
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader(entry: entry, shown: count)
            ForEach(rows, id: \.first?.id) { row in
                HStack(spacing: 6) {
                    ForEach(row) { item in
                        Link(destination: UsageWidgetView.routeURL(for: item, at: entry.date)) {
                            Tile(item: item, date: entry.date, showsSecond: showsSecond || items.count <= 2, roomy: items.count <= 2)
                        }
                        .foregroundStyle(.primary)
                    }
                    if row.count == 1, items.count > 1 {
                        Color.clear
                    }
                }
            }
        }
    }
}

private struct Tile: View {
    var item: ReadingCache.Item
    var date: Date
    var showsSecond: Bool
    var roomy = false

    var body: some View {
        let reading = RowReading(item, date: date)
        let provider = reading.provider
        let compactPair = reading.pair != nil && !showsSecond
        let compactLayout = compactPair ? UsageWidgetView.compactPairedTileLayout(for: reading) : nil
        VStack(alignment: .leading, spacing: roomy ? 6 : (compactPair ? 1 : (showsSecond && reading.pair != nil ? 3 : 4))) {
            ViewThatFits(in: .horizontal) {
                if provider.name != provider.shortName {
                    top(reading, name: provider.name)
                }
                top(reading, name: provider.shortName)
            }
            if let window = reading.window {
                if window.isMetered {
                    WidgetMeter(used: window.used, isStale: reading.isFaded, pace: reading.pace, tone: reading.tone, height: roomy ? 6 : 4, isAwaitingReading: reading.isAwaiting)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(compactLayout?.limitTitle ?? reading.limitTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 2)
                        RowStatus(reading: reading, date: date)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(reading.limitTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        figure(reading, size: roomy ? 20 : 15)
                    }
                }
                if compactPair, let pair = reading.pair {
                    CompactBalance(pair: pair, extraTitle: compactLayout?.extraTitle)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(pair.weeklyDescription)
                        .accessibilityValue(reading.pendingCaption ?? "")
                } else if let pair = reading.pair {
                    ModelBalance(pair: pair, pendingCaption: reading.pendingCaption)
                    if showsSecond, let second = reading.secondaryWindow(date: date) {
                        SecondWindowLine(window: second, isStale: false, tone: item.widgetTone(second, at: date), pairedAt: reading.pair == nil ? nil : date)
                    } else if showsSecond, let caption = reading.pendingCaption {
                        PendingQuotaLine(caption: caption)
                    }
                } else if showsSecond {
                    if provider.isLive, let second = provider.secondWindow(lead: window, now: date) {
                        SecondWindowLine(window: second, isStale: false, tone: item.widgetTone(second, at: date), pairedAt: reading.pair == nil ? nil : date)
                    } else if let series = item.history[window.id], !series.isEmpty {
                        Sparkline(history: series, lineWidth: 1, level: reading.tone.historyColor(for: window, history: series))
                            .frame(maxWidth: .infinity)
                            .frame(height: 13)
                    }
                }
            }
        }
        .padding(.horizontal, roomy ? 10 : 9)
        .padding(.vertical, roomy ? 8 : (compactPair ? 2 : 6))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showsSecond && !roomy ? .topLeading : .leading)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: roomy ? 14 : 12, style: .continuous))
        .opacity(provider.isLive ? 1 : 0.8)
    }

    private func top(_ reading: RowReading, name: String) -> some View {
        HStack(alignment: .center, spacing: 3) {
            ProviderMark(provider: reading.provider, size: roomy ? 18 : 16)
            Text(name)
                .font((roomy ? Font.footnote : .caption).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            if reading.window?.isMetered != false {
                figure(reading, size: roomy ? 18 : 15)
                    .layoutPriority(1)
            } else if reading.isFaded {
                RowStatus(reading: reading, date: date)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
    }

    private func figure(_ reading: RowReading, size: CGFloat) -> some View {
        HeadlineValue(ReadingText.headline(reading.window, now: date), size: size, weight: .semibold, design: .rounded)
            .foregroundStyle(headlineStyle(reading.window, isLive: reading.provider.isLive))
            .widgetAccentable()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

private extension WeeklyPair {
    var shortBalance: String {
        if sharedLimit != nil { return "\(balanceTitle) ⊘" }
        return blockedSession.map { "\(balanceTitle) \(Self.duration($0))⊘" } ?? balanceTitle
    }

    var shortLimit: String {
        compactReachedName.count > 6 ? "\(compactReachedName) ⊘" : "\(compactReachedName) full"
    }

    var compactLine: String {
        func compact(_ name: String) -> String {
            name.count > 7 ? String(name.prefix(6)) + "…" : name
        }
        let balance = hasBlockedBalance ? shortBalance : compact(balanceTitle)
        return "\(shortLimit) · \(balance) \(leftText)"
    }
}

private extension ReadingCache.Item {
    func widgetTone(_ window: RelayWindow, at date: Date) -> PaceTone {
        provider.paceTone(for: window, pace: pace(for: window, now: date), now: date)
    }
}

private struct CircularWidget: View {
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.widgetPreviewStyle) private var preview
    var item: ReadingCache.Item
    var isSample: Bool
    var date: Date

    var body: some View {
        let reading = RowReading(item, date: date)
        let window = reading.window
        Group {
            if let pair = reading.pair {
                ZStack {
                    AccessoryWidgetBackground()
                    WeeklyBalanceDial(pair: pair, monogram: isSample ? "Sample" : item.provider.monogram, tint: (preview?.renderingMode ?? mode) == .fullColor ? item.widgetTone(pair.other, at: date).color() : .primary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(isSample ? "Sample, " : "")\(item.provider.name), \(pair.weeklyDescription)")
            } else if let window, !window.isMetered, let amount = window.amount {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Text(window.isAwaitingReading(at: date) ? "—" : ReadingText.circleAmount(amount))
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .minimumScaleFactor(0.5)
                        Text(isSample ? "Sample" : window.isAwaitingReading(at: date) ? "Reset" : item.provider.monogram)
                            .font(.system(size: 10, weight: .semibold))
                            .minimumScaleFactor(0.6)
                    }
                    .lineLimit(1)
                    .padding(6)
                    .widgetAccentable()
                }
            } else {
                Gauge(value: min(max(window?.meterUsed(at: date) ?? 0, 0), 100), in: 0...100) {
                    Text(window?.isAwaitingReading(at: date) == true ? "Reset" : isSample ? "Sample" : item.provider.monogram)
                        .font(.system(size: isSample ? 7.5 : 9, weight: .semibold))
                        .tracking(isSample ? -0.2 : 0)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } currentValueLabel: {
                    Text(window.map { $0.isAwaitingReading(at: date) ? "—" : ReadingText.usedPercentText($0) } ?? "–")
                        .monospacedDigit()
                }
                .gaugeStyle(.accessoryCircular)
                .tint((preview?.renderingMode ?? mode) == .fullColor ? reading.tone.color() : .primary)
                .widgetAccentable()
            }
        }
        .widgetURL(UsageWidgetView.routeURL(for: item, at: date))
        .opacity(item.provider.isLive && window?.isAwaitingReading(at: date) != true ? 1 : 0.65)
        .accessibilityValue(reading.checkDescription(at: date))
    }
}

private struct RectangularWidget: View {
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.widgetPreviewStyle) private var preview
    var items: [ReadingCache.Item]
    var date: Date
    var isSample: Bool

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 2) {
                rows(items)
                statusLine
            }
            VStack(alignment: .leading, spacing: 3) {
                rows(Array(items.prefix(2)))
                statusLine
            }
        }
        .widgetURL(items.first.map { UsageWidgetView.routeURL(for: $0, at: date) })
    }

    private var sampleLine: some View {
        Text("Sample data")
            .font(.caption2)
            .lineLimit(1)
    }

    @ViewBuilder
    private var statusLine: some View {
        if isSample {
            sampleLine
        } else if let item = items.first(where: { RowReading($0, date: date).attention(at: date) != nil }),
                  let note = RowReading(item, date: date).attention(at: date) {
            let stale = items.filter { !$0.provider.isLive }.count
            Text("\(item.provider.shortName) · \(note)" + (stale > 0 ? " · \(stale) stale" : ""))
                .font(.caption2.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7)
                .foregroundStyle(UsageRanking.limitWarning(for: item.provider, now: date) == nil ? Color.secondary : TokenroomTokens.criticalText)
        } else if items.contains(where: { !$0.provider.isLive }) {
            Text("\(items.filter { !$0.provider.isLive }.count) stale").font(.caption2).lineLimit(1)
        } else if let first = items.first, let resetsAt = first.provider.leadWindow(now: date, history: first.history)?.resetsAt, resetsAt > date {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise").accessibilityLabel("Resets in")
                Text(first.provider.shortName)
                ResetCountdown(resetsAt: resetsAt, date: date).monospacedDigit()
            }.font(.caption2).lineLimit(1)
        }
    }

    private func rows(_ items: [ReadingCache.Item]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 2) {
            ForEach(items) { item in
                let reading = RowReading(item, date: date)
                if let pair = reading.pair {
                    GridRow {
                        HStack(spacing: 3) {
                            WeeklyBalanceRing(pair: pair, tint: (preview?.renderingMode ?? mode) == .fullColor ? item.widgetTone(pair.other, at: date).color() : .primary, side: 12, showsValue: false)
                                .widgetAccentable()
                            Text("\(item.provider.monogram) \(pair.compactLine)")
                        }
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.46)
                        .gridCellColumns(3)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(item.provider.name), \(pair.weeklyDescription)")
                        .accessibilityValue(reading.checkDescription(at: date))
                    }
                } else {
                    single(reading)
                }
            }
        }
    }

    private func single(_ reading: RowReading) -> some View {
        let window = reading.window
        return GridRow {
            Text(reading.provider.shortName)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            if window?.isMetered == false {
                HStack(spacing: 0) {
                    Spacer(minLength: 4)
                    Text(ReadingText.headline(window, now: date))
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                        .fixedSize()
                }
                .gridCellColumns(2)
            } else {
                WidgetMeter(used: window?.used ?? 0,
                            isStale: reading.isFaded,
                            pace: reading.pace, tone: reading.tone,
                            height: 4,
                            isAwaitingReading: reading.isAwaiting)
                    .frame(minWidth: 44)
                Text(ReadingText.headline(window, now: date))
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                    .gridColumnAlignment(.trailing)
            }
        }
        .opacity(reading.isFaded ? 0.65 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityValue(reading.checkDescription(at: date))
    }
}

private struct InlineWidget: View {
    var items: [ReadingCache.Item]
    var isSample: Bool
    var date: Date

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(items)
            line(Array(items.prefix(2)))
            line(Array(items.prefix(1)))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func line(_ items: [ReadingCache.Item]) -> some View {
        Text(summary(items, spoken: false))
            .accessibilityLabel(summary(items, spoken: true))
    }

    private func summary(_ items: [ReadingCache.Item], spoken: Bool) -> String {
        let readings = items.map { item in
            let reading = RowReading(item, date: date)
            if let pair = reading.pair {
                if spoken {
                    return [item.provider.name, pair.weeklyDescription, reading.pendingCaption].compactMap { $0 }.joined(separator: ", ")
                }
                return "\(item.provider.monogram) \(pair.compactLine)"
            }
            return "\(item.provider.shortName) \(ReadingText.headline(reading.window, now: date))" + (ReadingText.attention(item.provider, now: date, lead: reading.window).map { " · \($0)" } ?? "")
        }
        let stale = items.filter { !$0.provider.isLive }.count
        return ((isSample ? ["Sample"] : []) + readings + (stale > 0 ? ["\(stale) stale"] : [])).joined(separator: " · ")
    }
}

private struct EmptyWidget: View {
    var isAccessory: Bool
    var provider: ProviderOption?
    var allHidden = false

    private var name: String? { provider?.providerID.flatMap(Provider.init(rawValue:))?.displayName }
    private var link: URL {
        if allHidden { return DeepLink.widgets.url }
        return provider?.providerID.map { DeepLink.provider($0).url } ?? DeepLink.settings.url
    }

    var body: some View {
        if isAccessory {
            Text(name.map { "\($0): no recent reading" } ?? (allHidden ? "No providers selected" : "No readings yet"))
                .font(.caption2)
                .accessibilityLabel(name.map { "\($0), no recent reading" } ?? (allHidden ? "No providers selected" : "No readings yet"))
                .widgetURL(link)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.50percent")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(name ?? (allHidden ? "No providers selected" : "No readings yet"))
                    .font(.headline)
                Text(name != nil ? "No recent reading. Open Tokenroom to refresh this provider."
                     : allHidden ? "Every provider is switched off for widgets. Tap to choose which ones show."
                     : "Open Tokenroom to connect your Mac, sign in to a plan, or add a key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .widgetURL(link)
        }
    }
}

private struct WidgetMeter: View {
    var used: Double
    var isStale: Bool
    var pace: Double? = nil
    var tone: PaceTone
    var height: CGFloat = 6
    var isAwaitingReading = false
    @Environment(\.widgetRenderingMode) private var systemRenderingMode
    @Environment(\.widgetPreviewStyle) private var preview

    var body: some View {
        if (preview?.renderingMode ?? systemRenderingMode) == .fullColor {
            MeterTrack(usedPercent: used, isStale: isStale, paceMark: pace, height: height, isAwaitingReading: isAwaitingReading, tint: tone.color())
        } else {
            FlatMeter(used: used, pace: isStale ? nil : pace, tint: .primary, height: height, isAwaitingReading: isAwaitingReading)
        }
    }
}

private struct ResetText: View {
    var window: RelayWindow
    var date: Date

    var body: some View {
        if let resetsAt = window.resetsAt, resetsAt > date {
            Text("Resets in \(ResetCountdown.text(resetsAt: resetsAt, date: date))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if window.isAwaitingReading(at: date) {
            Text("Reset · awaiting reading")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct ResetCountdown: View {
    var resetsAt: Date
    var date: Date

    var body: some View {
        if Self.ticks(resetsAt: resetsAt, date: date) {
            Text("59:59")
                .hidden()
                .overlay(alignment: .trailing) {
                    Text(timerInterval: date...resetsAt, countsDown: true)
                        .multilineTextAlignment(.trailing)
                }
        } else {
            Self.text(resetsAt: resetsAt, date: date)
        }
    }

    static func ticks(resetsAt: Date, date: Date) -> Bool {
        resetsAt > date && resetsAt.timeIntervalSince(date) < ReadingCache.countdownTicksWithin
    }

    static func text(resetsAt: Date, date: Date) -> Text {
        guard resetsAt > date else { return Text("now") }
        if ticks(resetsAt: resetsAt, date: date) {
            return Text(timerInterval: date...resetsAt, countsDown: true)
        }
        return Text(RelativeTime.remaining(until: resetsAt, now: date))
    }
}

private struct SampleTag: View {
    var body: some View {
        Text("Sample")
            .font(.system(size: 9, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .foregroundStyle(.secondary)
    }
}

private func headlineStyle(_ window: RelayWindow?, isLive: Bool) -> Color {
    guard let window, window.isMetered else { return .primary }
    guard isLive else { return Color.primary.opacity(0.75) }
    return TokenroomTokens.ink(remaining: 100 - window.used, isStale: false)
}
