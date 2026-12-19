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
    @Environment(\.widgetFamily) private var systemFamily
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var family: WidgetFamily { preview ?? systemFamily }

    var body: some View {
        content
            .widgetURL(link)
            .opacity(entry.items.first?.provider.isLive == false ? 0.7 : 1)
            .accessibilityValue(entry.items.first.map { "Last successful check \(RelativeTime.ago($0.provider.checkedAt ?? $0.provider.fetchedAt, now: entry.date))\($0.provider.isLive ? "" : ", stale")" + (ReadingText.attention($0.provider, now: entry.date, lead: $0.provider.leadWindow(now: entry.date, history: $0.history)).map { ", \($0)" } ?? "") } ?? "No readings")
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
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(entry.items.prefix(entry.isSample ? 2 : 3)) { item in
                        if let pair = item.provider.weeklyPair(now: entry.date) {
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
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(item.provider.name), \(pair.weeklyDescription)")
                            .accessibilityValue(item.provider.pendingQuotaCaption(now: entry.date) ?? "")
                        } else {
                            standardRow(item)
                        }
                    }
                    let stale = entry.items.filter { !$0.provider.isLive }.count
                    if let item = entry.items.first(where: { warning($0) != nil }),
                       let note = warning(item) {
                        Text("\(item.provider.shortName) · \(note)" + (stale > 0 ? " · \(stale) stale" : ""))
                            .font(.caption2).lineLimit(2).minimumScaleFactor(0.7)
                            .foregroundStyle(UsageRanking.limitWarning(for: item.provider, now: entry.date) == nil ? Color.secondary : TokenroomTokens.criticalText)
                    } else {
                        if stale > 0 { Text("\(stale) stale").font(.caption2).foregroundStyle(.secondary) }
                    }
                    if entry.isSample {
                        Text("Sample data")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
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
                                .minimumScaleFactor(0.5)
                            Text(entry.isSample ? "Sample" : window.isAwaitingReading(at: entry.date) ? "Reset" : first.provider.monogram)
                                .font(.system(size: 10, weight: .medium))
                                .minimumScaleFactor(0.6)
                        }
                        .lineLimit(1)
                        .padding(4)
                    }
                } else {
                    Gauge(value: used, in: 0...100) {
                        if window?.isAwaitingReading(at: entry.date) == true {
                            Text("Reset")
                                .accessibilityLabel(ReadingText.awaitingReading)
                        } else {
                            ProviderMark(provider: first.provider, size: 13)
                        }
                    } currentValueLabel: {
                        if entry.isSample {
                            Text("Sample")
                                .font(.system(size: 9, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        } else {
                            Text(window?.isAwaitingReading(at: entry.date) == true ? "—" : (window.map(ReadingText.usedPercentText) ?? TokenroomFormat.percentText(used)))
                                .monospacedDigit()
                        }
                    }
                    .gaugeStyle(.accessoryCircular)
                    .tint(ringTint(first, window))
                }
            }
        } else {
            Image(systemName: "gauge.with.dots.needle.50percent")
        }
    }

    private func warning(_ item: ReadingCache.Item) -> String? {
        if let pair = item.provider.weeklyPair(now: entry.date) {
            return pair.additionalWarning ?? item.provider.pendingQuotaCaption(now: entry.date)
        }
        return item.attention(now: entry.date)
    }

    private func sessionMarks(_ pair: WeeklyPair) -> Text {
        let session = pair.reachedSession == nil ? Text("") : Text("\(Image(systemName: "hourglass.bottomhalf.filled")) ")
        let lock = pair.hasBlockedBalance ? Text("\(Image(systemName: "lock.fill")) ") : Text("")
        return Text("\(session)\(lock)")
    }

    private func standardRow(_ item: ReadingCache.Item) -> some View {
        let row = item.provider.leadWindow(now: entry.date, history: item.history)
        return HStack(spacing: 4) {
            Text(item.provider.shortName)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 72, alignment: .leading)
                .lineLimit(1)
            if row?.isMetered == false, row?.amount != nil {
                Spacer(minLength: 0)
            } else {
                let stale = !item.provider.isLive || row?.isAwaitingReading(at: entry.date) == true
                FlatMeter(used: row?.used ?? 0,
                          pace: stale ? nil : row.flatMap { item.pace(for: $0, now: entry.date)?.elapsedFraction },
                          tint: ringTint(item, row),
                          isAwaitingReading: row?.isAwaitingReading(at: entry.date) == true)
            }
            Text(ReadingText.headline(row, now: entry.date))
                .font(.system(size: 12).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .opacity(item.provider.isLive && row?.isAwaitingReading(at: entry.date) != true ? 1 : 0.65)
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
        guard renderingMode == .fullColor, let window else { return .primary }
        return item.provider.paceTone(for: window, pace: item.pace(for: window, now: entry.date), now: entry.date).color()
    }
}

struct ResetSoonView: View {
    var item: ReadingCache.Item?
    var windowID: String?
    var isSample = false

    var body: some View {
        if let item, let window = item.provider.window(configured: windowID) {
            let date = Date.now
            HStack(spacing: 8) {
                ProviderMark(provider: item.provider, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(item.provider.shortName)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 2)
                        Text(ReadingText.headline(window, now: date))
                            .monospacedDigit()
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                    .font(.headline)
                    Group {
                        Text(isSample ? "Sample data" : window.displayTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if window.isAwaitingReading(at: date) {
                            Text("Reset · awaiting reading")
                        } else if !item.provider.isLive, let checked = item.provider.checkedAt ?? item.provider.fetchedAt {
                            Text(ReadingText.asOf(checked, now: date))
                        } else if let resetsAt = window.resetsAt, resetsAt > date {
                            if window.windowKind == .billingCycle || window.windowKind == .monthly {
                                Text("Resets \(resetsAt.formatted(.dateTime.month(.abbreviated).day()))")
                            } else {
                                Text("Resets in \(Text(resetsAt, style: .relative))")
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .widgetURL(DeepLink.provider(item.provider.usageRoute(for: window.id)).url)
        } else {
            Text("No window resets soon")
                .font(.footnote)
        }
    }
}
#endif
