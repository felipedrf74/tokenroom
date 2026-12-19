import Charts
import SwiftUI

struct ProviderDetailView: View {
    var reading: MobileStore.Reading
    var date: Date = .now
    var refreshNote: String?
    @State private var followError: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileShowsSampleData) private var showsSampleData

    private var provider: RelayProvider { reading.provider }

    private var orderedWindows: [RelayWindow] {
        let windows = provider.quotaWindows
        guard let primary = provider.primaryWindow, windows.contains(primary) else { return windows }
        return [primary] + windows.filter { $0.id != primary.id }
    }

    var body: some View {
        List {
            if let lead = heroWindow {
                let candidate = LiveActivities.candidate(in: provider, preferring: (provider.id == Provider.grok.rawValue || provider.sharedXConnections != nil) ? lead.id : nil, now: date)
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                        if let history = reading.history[lead.id], !history.isEmpty {
                            Divider().opacity(0.6)
                            leadHistoryBlock(lead, history: history)
                        }
                    }
                    .padding(.vertical, 6)
                } footer: {
                    if showsSampleData, candidate != nil {
                        Text("Turn off Sample Data to follow your own usage.")
                    }
                }
                if !showsSampleData, let candidate,
                   (provider.id == Provider.grok.rawValue || provider.sharedXConnections != nil) ? candidate.id == lead.id : true {
                    let preferred = (provider.id == Provider.grok.rawValue || provider.sharedXConnections != nil) ? lead.id : nil
                    Section {
                        FollowButton(provider: provider, forecast: pace(for:), preferring: preferred) { followError = $0 }
                    } footer: {
                        Text(followError ?? "Shows a countdown to the \(WindowNames.inSentence(candidate.displayTitle)) reset on the Lock Screen and in the Dynamic Island until it resets.")
                    }
                }
            } else if orderedWindows.isEmpty {
                Section {
                    header
                }
            }
            ForEach(Array(orderedWindows.enumerated()), id: \.element.id) { index, window in
                let isLead = index == 0 && heroWindow?.id == window.id
                if !isLead {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            if heroWindow == nil, index == 0 {
                                header
                            }
                            WindowDetail(
                                window: window,
                                history: reading.history[window.id],
                                provider: provider,
                                isStale: !provider.isLive || provider.isIndividuallyStale(window, now: date) || window.isAwaitingReading(at: date),
                                date: date,
                                isLead: false
                            )
                        }
                        .padding(.vertical, 4)
                    } header: {
                        if heroWindow != nil || index > 0 {
                            Text(window.displayTitle)
                        }
                    }
                    let followsByWindow = provider.id == Provider.grok.rawValue || provider.sharedXConnections != nil
                    let preferred = followsByWindow ? window.id : nil
                    if !showsSampleData,
                       let candidate = LiveActivities.candidate(in: provider, preferring: preferred, now: date),
                       followsByWindow && candidate.id == window.id {
                        Section {
                            FollowButton(provider: provider, forecast: pace(for:), preferring: preferred) { followError = $0 }
                        } footer: {
                            Text(followError ?? "Shows a countdown to the \(WindowNames.inSentence(candidate.displayTitle)) reset on the Lock Screen and in the Dynamic Island until it resets.")
                        }
                    }
                }
            }
            if let banked = provider.availableBanked(at: date) {
                Section {
                    Text(ReadingText.banked(banked, now: date))
                    ForEach(Array(banked.expiries.filter { $0 > date }.sorted().enumerated()), id: \.offset) { _, expiry in
                        LabeledContent("Expires", value: expiry.formatted(date: .abbreviated, time: .shortened))
                    }
                } header: {
                    Text("Banked resets")
                } footer: {
                    Text("A banked reset clears a limit early. Use one from \(provider.shortName) when a limit runs out; Tokenroom only shows them.")
                }
            }
            if let extra = provider.extra, let text = ReadingText.extra(extra) {
                Section("Beyond the plan") {
                    Text(text)
                }
            }
            Section {
                LabeledContent("From", value: reading.source)
                if provider.isLive, let checked = provider.checkedAt ?? provider.fetchedAt {
                    LabeledContent("Last successful check", value: RelativeTime.ago(checked, now: date))
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(reading.source == SampleData.sourceLabel ? "Sample data" : reading.origin.phrase)
                    Text((provider.windows.contains(where: \.isMetered) ? "The line on each meter marks an even pace: where usage would be if spread evenly across the window. " : "") + "Tokenroom isn't affiliated with \(provider.name).")
                }
            }
        }
        .navigationTitle(provider.name)
        .navigationBarTitleDisplayMode(.large)
    }

    private var heroWindow: RelayWindow? {
        orderedWindows.first.flatMap { $0.isMetered ? $0 : nil }
    }

    private var heroPace: Pace? {
        heroWindow.flatMap { pace(for: $0) }
    }

    private func pace(for window: RelayWindow) -> Pace? {
        UsageRanking.pace(for: window, in: provider, history: reading.history[window.id], now: date)
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            sourceRow
            if provider.sharedXConnections != nil, let source = Provider(rawValue: provider.id) {
                SharedXPlanCaption(source: source)
            }
            if let window = heroWindow {
                let stale = !provider.isLive || window.isAwaitingReading(at: date)
                let isOrgSpend = provider.category == "orgSpend" && window.amount != nil
                let tracks = provider.quotaTracks(now: date)
                let style = tracks.map { QuotaStyle(provider: provider, tracks: $0, outerPace: pace(for: $0.outer), innerPace: pace(for: $0.inner), date: date) }
                let pair = provider.weeklyPair(now: date)
                let layout = tracks != nil && typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 16))
                layout {
                    if let style {
                        QuotaRings(style: style, side: 104)
                            .overlay {
                                Text("Used")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.55)
                                    .frame(width: 44)
                                    .accessibilityHidden(true)
                            }
                    } else {
                        UsageRing(used: window.used, isStale: stale, label: ReadingText.headline(window, now: date), lineWidth: 9, paceMark: heroPace?.elapsedFraction,
                                  isAwaitingReading: window.isAwaitingReading(at: date), tint: provider.paceTone(for: window, pace: heroPace, now: date).color())
                            .frame(width: 98, height: 98)
                            .padding(.leading, 2)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if let style {
                            QuotaLegend(style: style)
                                .padding(.bottom, 4)
                        }
                        if let tracks, !tracks.contains(window), !window.isAwaitingReading(at: date) {
                            Text("\(window.displayTitle) · \(ReadingText.headline(window, now: date)) used")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else if pair?.other.id != window.id {
                            Text(window.displayTitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if isOrgSpend, let amount = window.amount.flatMap({ ReadingText.amountDetail($0) }) {
                            Text(amount)
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                            if !stale, let forecast = Forecast.text(for: window, history: reading.history[window.id], checkedAt: provider.effectiveCheckedAt(for: window), now: date) {
                                forecastText(forecast)
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !window.isAwaitingReading(at: date) {
                                Text("\(TokenroomFormat.percentText(100 - window.used))% \(ReadingText.remainingLabel(isLive: provider.isLive))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if window.isAwaitingReading(at: date) {
                            Text("Reset · awaiting reading")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else if let pair, pair.other.id == window.id {
                            WeeklyQuotaLine(pair: pair, tracks: tracks)
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                let remaining = tracks == nil ? "\(TokenroomFormat.percentText(100 - window.used))%" : WeeklyPair.remainingPercent(used: window.used)
                                HeadlineValue(remaining, style: .title3, signStyle: .footnote, weight: .medium)
                                Text(ReadingText.remainingLabel(isLive: provider.isLive))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                if let pair, pair.other.id != window.id {
                    WeeklyQuotaLine(pair: pair, tracks: tracks)
                }
                LimitObservation(window: window, provider: provider)
                if !isOrgSpend {
                    amountLines(window, isStale: stale)
                }
            }
            let facts = UsageFacts.facts(for: heroWindow, pace: heroPace, plan: provider.plan, checkedAt: nil, isStale: !provider.isLive, now: date)
            if !facts.isEmpty {
                Divider().opacity(0.6)
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        UsageFactsGrid(facts: facts, fitsContent: true, labelFont: .caption, valueFont: .subheadline.weight(.medium), detailFont: .caption, spacing: 12, showsDividers: true)
                    }
                    UsageFactsGrid(facts: facts, columns: typeSize.isAccessibilitySize ? 1 : 2, labelFont: .caption, valueFont: .subheadline.weight(.medium), detailFont: .caption, detailLines: 4)
                }
            }
        }
    }

    @ViewBuilder
    private func leadHistoryBlock(_ window: RelayWindow, history: UsageHistory) -> some View {
        let dotLevel = provider.paceTone(for: window, pace: pace(for: window), now: date).historyColor(for: window, history: history)
        VStack(alignment: .leading, spacing: 6) {
            Text(ReadingText.historyTitle(window, isLead: true))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            HistoryChart(history: history, level: dotLevel)
                .frame(height: 112)
            Text(Sparkline.summary(history))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func amountLines(_ window: RelayWindow, isStale: Bool) -> some View {
        let forecast = isStale ? nil : Forecast.text(for: window, history: reading.history[window.id], checkedAt: provider.effectiveCheckedAt(for: window), now: date)
        let amount = window.amount.flatMap { ReadingText.amountDetail($0) }
        if amount != nil || forecast != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let amount {
                    Text(amount).font(.subheadline)
                }
                if let forecast {
                    forecastText(forecast)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func forecastText(_ forecast: String) -> Text {
        let warning = ", over budget"
        guard forecast.hasSuffix(warning) else { return Text(forecast).foregroundStyle(.secondary) }
        let lead = Text(forecast.dropLast(warning.count)).foregroundStyle(.secondary)
        return Text("\(lead)\(Text(warning).foregroundStyle(TokenroomTokens.accentText))")
    }

    private var sourceRow: some View {
        let refresh = RefreshPresentation(reading: reading, note: refreshNote, now: date)
        return HStack(spacing: 10) {
            ProviderMark(provider: provider, size: 28)
            VStack(alignment: .leading, spacing: 4) {
                if !provider.isLive {
                    Text(ReadingText.lastChecked(provider.checkedAt ?? provider.fetchedAt, now: date))
                        .font(.footnote.weight(.medium))
                    if let message = refresh.staleCause {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else if let category = categoryLine {
                    Text(category)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let note = refresh.note {
                    Text(note)
                        .font(.footnote.weight(.medium))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var categoryLine: String? {
        switch provider.category {
        case "subscription": "Subscription"
        case "apiBalance": "Pay as you go"
        case "orgSpend": "Organization billing"
        default: nil
        }
    }
}

private struct LimitObservation: View {
    let window: RelayWindow
    let provider: RelayProvider

    var body: some View {
        if let observed = RefreshPresentation.distinctCheck(for: window, in: provider) {
            Text("As of \(observed.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WindowDetail: View {
    var window: RelayWindow
    var history: UsageHistory?
    var provider: RelayProvider
    var isStale: Bool
    var date: Date
    var isLead = false

    private var pace: Pace? {
        window.isMetered ? UsageRanking.pace(for: provider.timedQuota(window), isStale: isStale, history: history, now: date) : nil
    }

    var body: some View {
        if !isLead {
            summary
        }
        if let history, !history.isEmpty, window.isMetered {
            VStack(alignment: .leading, spacing: 6) {
                Text(ReadingText.historyTitle(window, isLead: isLead))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HistoryChart(history: history, level: provider.paceTone(for: window, pace: pace, now: date).historyColor(for: window, history: history))
                    .frame(height: 110)
                Text(Sparkline.summary(history))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
        } else if isLead {
            Text(ReadingText.reset(window, now: date) ?? window.displayTitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                HeadlineValue(ReadingText.headline(window, now: date), style: window.isMetered ? .title2 : .largeTitle, signStyle: .callout)
                    .foregroundStyle(window.isMetered ? TokenroomTokens.ink(remaining: 100 - window.used, isStale: isStale) : .primary)
                if window.isMetered, !window.isAwaitingReading(at: date) {
                    Text("used")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let amount = window.amount, let detail = ReadingText.amountDetail(amount), detail != ReadingText.headline(window, now: date) {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if window.isAwaitingReading(at: date) {
                    Text("Reset · awaiting reading")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if let resetsAt = window.resetsAt, let relative = RelativeTime.resets(resetsAt, now: date) {
                    Text(relative.capitalizedFirst)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            if window.isMetered {
                MeterTrack(usedPercent: window.used, remaining: 100 - window.used, isStale: isStale || window.isAwaitingReading(at: date), paceMark: pace?.elapsedFraction, height: 7,
                           isAwaitingReading: window.isAwaitingReading(at: date), tint: provider.paceTone(for: window, pace: pace, now: date).color())
            }
            if !window.isMetered {
                Text(window.displayTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LimitObservation(window: window, provider: provider)
            if !isStale, let forecast = Forecast.text(for: window, history: history, checkedAt: provider.effectiveCheckedAt(for: window), now: date) {
                Text(forecast)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if window.isMetered {
                let resetExact = window.isAwaitingReading(at: date) ? nil : window.resetsAt?.formatted(date: .abbreviated, time: .shortened)
                if pace != nil || resetExact != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let pace {
                            Text(pace.caption(now: date))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(PaceStyle.color(pace.severity))
                        }
                        Spacer(minLength: 4)
                        if let resetExact {
                            Text(resetExact)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct HistoryChart: View {
    var history: UsageHistory
    var level: Color?

    private struct Point: Identifiable {
        var date: Date
        var used: Double
        var id: Date { date }
    }

    var body: some View {
        let points = history.points.map { Point(date: $0.date, used: $0.used) }
        Chart {
            ForEach(points) { point in
                AreaMark(x: .value("Hour", point.date), y: .value("Used", point.used))
                    .foregroundStyle(LinearGradient(colors: [TokenroomTokens.chartAreaTop, TokenroomTokens.chartArea.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Hour", point.date), y: .value("Used", point.used))
                    .foregroundStyle(TokenroomTokens.chartLine)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let level, let latest = points.last {
                PointMark(x: .value("Hour", latest.date), y: .value("Used", latest.used))
                    .foregroundStyle(level)
                    .symbolSize(32)
            }
            ForEach(history.resets ?? [], id: \.self) { reset in
                RuleMark(x: .value("Reset", reset))
                    .foregroundStyle(Color.primary.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .accessibilityLabel("Reset")
                    .accessibilityValue(reset.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(values: [0, 50, 100]) { value in
                AxisGridLine().foregroundStyle(TokenroomTokens.track)
                AxisValueLabel {
                    if let percent = value.as(Int.self) {
                        Text("\(percent)%")
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.narrow))
            }
        }
        .accessibilityLabel("Usage over the last 7 days")
        .accessibilityValue(Sparkline.summary(history))
    }
}
