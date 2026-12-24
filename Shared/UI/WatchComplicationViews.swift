#if os(watchOS)
import SwiftUI
import WidgetKit

struct ComplicationEntry: TimelineEntry {
    var date: Date
    var items: [ReadingCache.Item]
    var isSample = false
}

struct ComplicationView: View {
    var entry: ComplicationEntry
    var preview: WidgetFamily? = nil
    var previewRenderingMode: WidgetRenderingMode? = nil
    @Environment(\.widgetFamily) private var systemFamily
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var family: WidgetFamily { preview ?? systemFamily }
    private var effectiveRenderingMode: WidgetRenderingMode { previewRenderingMode ?? renderingMode }

    var body: some View {
        content
            .widgetURL(link)
            .opacity(family != .accessoryRectangular && isFirstReadingStale ? 0.7 : 1)
            .accessibilityValue(entry.items.first.map { "Last successful check \(RelativeTime.ago($0.provider.checkedAt ?? $0.provider.fetchedAt, now: entry.date))\($0.provider.isLive ? "" : ", stale")" + (ReadingText.attention($0.provider, now: entry.date, lead: $0.provider.leadWindow(now: entry.date, history: $0.history)).map { ", \($0)" } ?? "") } ?? "No readings")
    }

    private var isFirstReadingStale: Bool {
        guard let first = entry.items.first else { return false }
        if !first.provider.isLive { return true }
        guard let window = first.provider.leadWindow(now: entry.date, history: first.history) else { return false }
        return first.provider.isIndividuallyStale(window, now: entry.date)
    }

    private var link: URL? {
        guard let first = entry.items.first, family == .accessoryCircular || family == .accessoryCorner else { return Self.listURL }
        return DeepLink.provider(first.provider.usageRoute(for: first.provider.leadWindow(now: entry.date, history: first.history)?.id)).url
    }

    private static let listURL = URL(string: "\(DeepLink.scheme)://usage")

    @ViewBuilder
    private var content: some View {
        if let first = entry.items.first {
            let window = first.provider.leadWindow(now: entry.date, history: first.history)
            let used = min(max(window?.meterUsed(at: entry.date) ?? 0, 0), 100)
            let pair = first.provider.weeklyPair(now: entry.date)
            switch family {
            case .accessoryCorner:
                let balance = window.flatMap { $0.isMetered ? nil : $0.amount }
                let headline = window?.isAwaitingReading(at: entry.date) == true ? "—" : (balance.map(ReadingText.circleAmount) ?? ReadingText.headline(window, now: entry.date))
                (pair.map { Text("\(sessionMarks($0))\($0.leftText)") } ?? Text(headline))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .widgetAccentable()
                    .widgetCurvesContent()
                    .widgetLabel {
                        if entry.isSample {
                            Text("Sample")
                        } else if let pair {
                            Text("\(first.provider.monogram) · \(pair.balanceTitle)")
                                .accessibilityLabel("\(first.provider.name) \(pair.weeklyDescription)")
                        } else if window?.isAwaitingReading(at: entry.date) == true {
                            Text("\(first.provider.shortName) · Reset · awaiting reading")
                        } else if balance != nil {
                            Text(first.provider.shortName)
                        } else {
                            Gauge(value: used, in: 0...100) {
                                Text(first.provider.shortName)
                            }
                            .tint(ringTint(first, window))
                        }
                    }
            case .accessoryRectangular:
                ViewThatFits(in: .vertical) {
                    rectangularContent(maxRows: entry.isSample ? 2 : 3)
                    rectangularContent(maxRows: 2)
                }
            case .accessoryInline:
                inlineText(spoken: false)
                    .accessibilityLabel(inlineText(spoken: true))
            default:
                if let pair {
                    ZStack {
                        AccessoryWidgetBackground()
                        WeeklyBalanceDial(pair: pair, monogram: entry.isSample ? "Sample" : first.provider.monogram, tint: ringTint(first, pair.other))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(entry.isSample ? "Sample, " : "")\(first.provider.name), \(pair.weeklyDescription)")
                } else if let window, !window.isMetered, let amount = window.amount {
                    ZStack {
                        AccessoryWidgetBackground()
                        VStack(spacing: 0) {
                            Text(window.isAwaitingReading(at: entry.date) ? "—" : ReadingText.circleAmount(amount))
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .minimumScaleFactor(0.5)
                                .widgetAccentable()
                            Text(entry.isSample ? "Sample" : window.isAwaitingReading(at: entry.date) ? "Reset" : first.provider.monogram)
                                .font(.system(size: entry.isSample ? 8 : 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .minimumScaleFactor(0.6)
                        }
                        .lineLimit(1)
                        .padding(4)
                    }
                } else {
                    let awaiting = window?.isAwaitingReading(at: entry.date) == true
                    Gauge(value: awaiting ? 0 : used, in: 0...100) {
                        if awaiting {
                            Text("Reset")
                                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                                .minimumScaleFactor(0.6)
                                .accessibilityLabel(ReadingText.awaitingReading)
                        } else if entry.isSample {
                            Text("Sample")
                                .font(.system(size: 7.5, weight: .semibold, design: .rounded))
                                .tracking(-0.2)
                                .minimumScaleFactor(0.6)
                        } else {
                            Text(first.provider.monogram)
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .minimumScaleFactor(0.6)
                        }
                    } currentValueLabel: {
                        Text(awaiting ? "—" : (window.map(ReadingText.usedPercentText) ?? TokenroomFormat.percentText(used)))
                            .monospacedDigit()
                            .minimumScaleFactor(0.65)
                    }
                    .gaugeStyle(.accessoryCircular)
                    .tint(ringTint(first, window))
                    .widgetAccentable()
                }
            }
        } else {
            Image(systemName: "gauge.with.dots.needle.50percent")
        }
    }

    private func rectangularContent(maxRows: Int) -> some View {
        let shown = Array(entry.items.prefix(maxRows))
        return VStack(alignment: .leading, spacing: 2) {
            Grid(alignment: .leading, horizontalSpacing: 4, verticalSpacing: 2) {
                ForEach(shown) { item in
                    if let pair = item.provider.weeklyPair(now: entry.date) {
                        GridRow {
                            HStack(spacing: 3) {
                                WeeklyBalanceRing(pair: pair, tint: ringTint(item, pair.other), side: 12, showsValue: false)
                                    .widgetAccentable()
                                Text(item.provider.monogram).fontWeight(.bold)
                                if pair.reachedSession != nil { Image(systemName: "hourglass.bottomhalf.filled") }
                                Text(pair.balanceTitle)
                                Spacer(minLength: 0)
                                if pair.hasBlockedBalance { Image(systemName: "lock.fill") }
                                Text(pair.leftText)
                                    .monospacedDigit()
                                    .fontWeight(.semibold)
                                    .layoutPriority(1)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .gridCellColumns(3)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(item.provider.name), \(pair.weeklyDescription)")
                            .accessibilityValue(item.provider.pendingQuotaCaption(now: entry.date) ?? "")
                        }
                        .opacity(item.provider.isLive ? 1 : 0.65)
                    } else {
                        standardGridRow(item)
                    }
                }
            }
            rectangularFooter(shown: shown)
        }
    }

    @ViewBuilder
    private func rectangularFooter(shown: [ReadingCache.Item]) -> some View {
        let stale = entry.items.filter { !$0.provider.isLive }.count
        if entry.isSample {
            HStack(spacing: 3) {
                Text("Sample")
                if let first = shown.first, let window = resetWindow(for: first), let resetsAt = window.resetsAt {
                    Text("·")
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .medium))
                        .accessibilityLabel("Resets in")
                    WatchResetCountdown(window: window, resetsAt: resetsAt, date: entry.date)
                        .monospacedDigit()
                }
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        } else if let footer = footerWarning(shown: shown) {
            Text("\(footer.provider) · \(footer.note)" + (stale > 0 ? " · \(stale) stale" : ""))
                .font(.system(size: 10.5, weight: footer.critical ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(footer.critical ? (effectiveRenderingMode == .fullColor ? TokenroomTokens.criticalText : Color.primary) : Color.secondary)
        } else if stale > 0 {
            Text("\(stale) stale")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if let first = shown.first(where: { resetWindow(for: $0) != nil }),
                  let window = resetWindow(for: first),
                  let resetsAt = window.resetsAt {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9.5, weight: .medium))
                    .accessibilityLabel("Resets in")
                Text(first.provider.shortName)
                    .lineLimit(1)
                WatchResetCountdown(window: window, resetsAt: resetsAt, date: entry.date)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
    }

    private func footerWarning(shown: [ReadingCache.Item]) -> (provider: String, note: String, critical: Bool)? {
        if let item = shown.first(where: { warning($0) != nil }),
           let note = warning(item) {
            let critical = UsageRanking.limitWarning(for: item.provider, now: entry.date) != nil || item.provider.weeklyPair(now: entry.date)?.additionalWarning != nil
            return (item.provider.shortName, note, critical)
        }
        for item in entry.items.dropFirst(shown.count) {
            guard item.provider.isLive else { continue }
            if let note = UsageRanking.limitWarning(for: item.provider, now: entry.date) {
                return (item.provider.shortName, note.replacingOccurrences(of: " weekly", with: ""), true)
            }
            if item.provider.quotaWindows.contains(where: {
                $0.isMetered && $0.used >= 100 && !$0.isAwaitingReading(at: entry.date) && !item.provider.isIndividuallyStale($0, now: entry.date)
            }) {
                return (item.provider.shortName, "limit reached", true)
            }
        }
        return nil
    }

    private func resetWindow(for item: ReadingCache.Item) -> RelayWindow? {
        guard item.provider.isLive else { return nil }
        if let pair = item.provider.weeklyPair(now: entry.date) {
            let candidate = pair.blockedSession ?? pair.full
            if let resetsAt = candidate.resetsAt, resetsAt > entry.date, !candidate.isAwaitingReading(at: entry.date) {
                return candidate
            }
            return nil
        }
        guard let window = item.provider.leadWindow(now: entry.date, history: item.history),
              let resetsAt = window.resetsAt,
              resetsAt > entry.date,
              !window.isAwaitingReading(at: entry.date),
              !item.provider.isIndividuallyStale(window, now: entry.date) else { return nil }
        return window
    }

    private func warning(_ item: ReadingCache.Item) -> String? {
        if let pair = item.provider.weeklyPair(now: entry.date) {
            if let additional = pair.additionalWarning {
                return additional.replacingOccurrences(of: " weekly", with: "")
            }
            return item.provider.pendingQuotaCaption(now: entry.date)
        }
        return item.attention(now: entry.date)?.replacingOccurrences(of: " weekly", with: "")
    }

    private func sessionMarks(_ pair: WeeklyPair) -> Text {
        let session = pair.reachedSession == nil ? Text("") : Text("\(Image(systemName: "hourglass.bottomhalf.filled")) ")
        let lock = pair.hasBlockedBalance ? Text("\(Image(systemName: "lock.fill")) ") : Text("")
        return Text("\(session)\(lock)")
    }

    private func standardGridRow(_ item: ReadingCache.Item) -> some View {
        let row = item.provider.leadWindow(now: entry.date, history: item.history)
        let stale = !item.provider.isLive || row?.isAwaitingReading(at: entry.date) == true
            || row.map { item.provider.isIndividuallyStale($0, now: entry.date) } == true
        return GridRow {
            Text(item.provider.shortName)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: 60, alignment: .leading)
            if row?.isMetered == false, row?.amount != nil {
                HStack(spacing: 0) {
                    Spacer(minLength: 4)
                    Text(ReadingText.headline(row, now: entry.date))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .gridCellColumns(2)
            } else {
                FlatMeter(used: row?.used ?? 0,
                          pace: stale ? nil : row.flatMap { item.pace(for: $0, now: entry.date)?.elapsedFraction },
                          tint: ringTint(item, row),
                          isAwaitingReading: row?.isAwaitingReading(at: entry.date) == true)
                    .frame(minWidth: 42)
                Text(ReadingText.headline(row, now: entry.date))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .gridColumnAlignment(.trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .opacity(stale ? 0.65 : 1)
    }

    private func inlineText(spoken: Bool) -> Text {
        let readings = entry.items.prefix(2).map { item in
            if let pair = item.provider.weeklyPair(now: entry.date) {
                if spoken {
                    return Text([item.provider.name, pair.weeklyDescription, item.provider.pendingQuotaCaption(now: entry.date)]
                        .compactMap { $0 }.joined(separator: ", "))
                }
                return Text("\(item.provider.monogram) \(pair.balanceTitle) \(sessionMarks(pair))\(pair.leftText)")
            }
            let window = item.provider.leadWindow(now: entry.date, history: item.history)
            return Text("\(item.provider.shortName) \(ReadingText.headline(window, now: entry.date))" + (ReadingText.attention(item.provider, now: entry.date, lead: window).map { " · \($0)" } ?? "") + (!item.provider.isLive ? " · stale" : ""))
        }
        let first = readings.first ?? Text("")
        let label = entry.isSample ? Text("Sample · \(first)") : first
        guard readings.count > 1 else { return label }
        return Text("\(label) · \(readings[1])")
    }

    private func ringTint(_ item: ReadingCache.Item, _ window: RelayWindow?) -> Color {
        guard effectiveRenderingMode == .fullColor, let window else { return .primary }
        return item.provider.paceTone(for: window, pace: item.pace(for: window, now: entry.date), now: entry.date).color()
    }
}

private struct WatchResetCountdown: View {
    var window: RelayWindow
    var resetsAt: Date
    var date: Date
    var liveUpTo: TimeInterval = ReadingCache.countdownTicksWithin

    var body: some View {
        if window.windowKind == .billingCycle || window.windowKind == .monthly {
            Text(resetsAt.formatted(.dateTime.month(.abbreviated).day()))
        } else if resetsAt > date, resetsAt.timeIntervalSince(date) < liveUpTo {
            Text(resetsAt.timeIntervalSince(date) < ReadingCache.countdownTicksWithin ? "59:59" : "9:59:59")
                .hidden()
                .overlay(alignment: .trailing) {
                    Text(timerInterval: date...resetsAt, countsDown: true)
                        .multilineTextAlignment(.trailing)
                }
        } else {
            Text(RelativeTime.remaining(until: resetsAt, now: date))
        }
    }
}

struct ResetSoonView: View {
    var item: ReadingCache.Item?
    var windowID: String?
    var date: Date = .now
    var isSample = false
    var previewRenderingMode: WidgetRenderingMode? = nil
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var effectiveRenderingMode: WidgetRenderingMode { previewRenderingMode ?? renderingMode }

    var body: some View {
        if let item, let window = item.provider.window(configured: windowID) {
            let state = WatchResetSoonState(provider: item.provider, window: window, date: date)
            let pace = state.isLive ? item.pace(for: window, now: date) : nil
            let tint: Color = effectiveRenderingMode == .fullColor
                ? item.provider.paceTone(for: window, pace: pace, now: date).color()
                : .primary
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    if effectiveRenderingMode == .fullColor {
                        ProviderMark(provider: item.provider, size: 18)
                    } else {
                        Text(item.provider.monogram)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.6)
                            .frame(width: 18, height: 18)
                            .background(.primary.opacity(0.18), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                            .widgetAccentable()
                            .accessibilityHidden(true)
                    }
                    Text(item.provider.shortName)
                        .font(.system(.subheadline, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    HeadlineValue(
                        ReadingText.headline(window, now: date),
                        size: 16,
                        weight: .semibold,
                        design: .rounded
                    )
                    .foregroundStyle(effectiveRenderingMode == .fullColor
                        ? (window.isMetered ? TokenroomTokens.ink(remaining: 100 - window.used, isStale: !state.isLive) : Color.primary)
                        : Color.primary)
                    .widgetAccentable()
                    .fixedSize(horizontal: true, vertical: false)
                }
                if window.isMetered {
                    FlatMeter(
                        used: window.used,
                        pace: pace?.elapsedFraction,
                        tint: tint,
                        height: 4,
                        isAwaitingReading: state.isAwaiting
                    )
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if state.isAwaiting {
                        Text("Reset · awaiting reading")
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    } else if state.isStale {
                        Text(state.staleFooter(now: date))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    } else {
                        Text(isSample ? "Sample" : window.displayTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        if let resetsAt = window.resetsAt, resetsAt > date {
                            Spacer(minLength: 3)
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10, weight: .medium))
                                    .accessibilityLabel("Resets")
                                WatchResetCountdown(window: window, resetsAt: resetsAt, date: date, liveUpTo: 12 * 3600)
                                    .monospacedDigit()
                            }
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            .opacity(state.isLive ? 1 : 0.7)
            .widgetURL(DeepLink.provider(item.provider.usageRoute(for: window.id)).url)
        } else {
            Text("No window resets soon")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
#endif
