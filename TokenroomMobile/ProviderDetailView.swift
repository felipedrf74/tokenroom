import Charts
import SwiftUI

struct ProviderDetailView: View {
    var reading: MobileStore.Reading
    var date: Date = .now
    var refreshNote: String?
    var isLive = false
    @State private var followError: String?
    @State private var historyID: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var provider: RelayProvider { reading.provider }

    var body: some View {
        let board = UsageBoard([(provider: provider, history: reading.history, source: reading.source, origin: reading.origin)], showsAllClose: true, now: date)
        let plan = board.plans[0]
        let lead = lead(of: plan)
        let others = provider.quotaWindows.filter { $0.id != lead?.id }
        let limits = others.filter(\.isMetered)
        let balances = others.filter { !$0.isMetered && $0.id != plan.summary.balance?.id }
        List {
            Section {
                PlanHero(reading: reading, plan: plan, lead: lead, date: date, refreshNote: refreshNote, isLive: isLive)
                    .padding(.vertical, 6)
            }
            if !limits.isEmpty {
                Section(titled(limits.count == 1 ? "Other limit" : "Other limits")) {
                    ForEach(limits) { window in
                        LimitRow(limit: limit(window, in: plan), reading: reading, plan: plan, date: date)
                            .padding(.vertical, 4)
                    }
                }
            }
            history(lead: lead)
            ForEach(balances) { window in
                Section(titled(window.displayTitle)) {
                    BalanceSummary(window: window, reading: reading, date: date)
                }
            }
            UsageBreakdown(provider: provider, date: date)
            if let banked = provider.availableBanked(at: date) {
                Section {
                    Text(ReadingText.banked(banked, now: date))
                    ForEach(Array(banked.expiries.filter { $0 > date }.sorted().enumerated()), id: \.offset) { _, expiry in
                        LabeledContent("Expires", value: expiry.formatted(date: .abbreviated, time: .shortened))
                    }
                } header: {
                    Text(titled("Banked resets"))
                } footer: {
                    Text("A banked reset clears a limit early. Use one from \(provider.shortName) when a limit runs out; Tokenroom only shows them.")
                }
            }
            if let extra = provider.extra, let text = ReadingText.extra(extra) {
                Section(titled("Beyond the plan")) {
                    Text(text)
                }
            }
            Section {
            } footer: {
                Text((provider.windows.contains(where: \.isMetered) ? "The line on each meter shows how much of the time has passed. Usage beyond it is ahead of pace. " : "") + "Tokenroom isn't affiliated with \(provider.name).")
            }
        }
        .navigationTitle(provider.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                FollowMenu(provider: provider, lead: lead?.id, date: date, forecast: pace(for:)) { followError = $0 }
            }
        }
        .alert("Couldn't follow it", isPresented: Binding(get: { followError != nil }, set: { if !$0 { followError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(followError ?? "")
        }
    }

    private func titled(_ title: String) -> String {
        provider.isLive ? title : title + ", last known"
    }

    private func lead(of plan: UsageBoard.Plan) -> RelayWindow? {
        if provider.followsLimitsSideBySide, let primary = provider.primaryQuota, primary.isMetered { return primary }
        return plan.summary.lead?.window
    }

    private func limit(_ window: RelayWindow, in plan: UsageBoard.Plan) -> PlanLimit {
        ([plan.summary.lead].compactMap { $0 } + plan.summary.others).first { $0.id == window.id }
            ?? PlanLimit(window, in: provider, pace: pace(for: window), isClose: false, now: date)
    }

    private func pace(for window: RelayWindow) -> Pace? {
        UsageRanking.pace(for: window, in: provider, history: reading.history[window.id], now: date)
    }

    @ViewBuilder
    private func history(lead: RelayWindow?) -> some View {
        let windows = ([lead].compactMap { $0 } + provider.quotaWindows.filter { $0.id != lead?.id })
            .filter { $0.isMetered && reading.history[$0.id]?.isEmpty == false }
        if let window = windows.first(where: { $0.id == historyID }) ?? windows.first, let history = reading.history[window.id] {
            Section("Used in the last 7 days") {
                VStack(alignment: .leading, spacing: 12) {
                    if windows.count > 1 {
                        let picker = Picker("Limit", selection: Binding(get: { window.id }, set: { historyID = $0 })) {
                            ForEach(windows) { Text($0.displayTitle).tag($0.id) }
                        }
                        if windows.count > 3 || typeSize.isAccessibilitySize {
                            picker.pickerStyle(.menu)
                        } else {
                            picker.pickerStyle(.segmented).labelsHidden()
                        }
                    } else {
                        Text(window.displayTitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    HistoryChart(history: history, level: provider.paceTone(for: window, pace: pace(for: window), now: date).historyColor(for: window, history: history))
                        .frame(height: 130)
                    Text(Sparkline.summary(history, unit: " used"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
            }
        }
    }
}

private struct PlanHero: View {
    var reading: MobileStore.Reading
    var plan: UsageBoard.Plan
    var lead: RelayWindow?
    var date: Date
    var refreshNote: String?
    var isLive: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var provider: RelayProvider { reading.provider }

    var body: some View {
        let lines = PlanLines(provider: provider, plan: shown, date: date)
        let refresh = RefreshPresentation(reading: reading, note: refreshNote, now: date)
        let qualifies = !provider.isLive && !typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if qualifies { status(refresh) }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 18))
            layout {
                PlanGlyph(provider: provider, plan: shown, date: date, side: shown.summary.lead == nil ? 64 : 104)
                VStack(alignment: .leading, spacing: 4) {
                    PlanAmount(plan: shown, isLive: provider.isLive, date: date, style: .largeTitle)
                        .fixedSize(horizontal: shown.summary.lead != nil && !typeSize.isAccessibilitySize, vertical: true)
                    if let window = shown.summary.lead?.window {
                        lines.title(window)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                        if !typeSize.isAccessibilitySize, let inner = trackBeside(window) {
                            lines.other(inner)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(lines.spokenOther(inner))
                        }
                    } else if let balance = shown.summary.balance, balance.displayTitle != "Balance" {
                        Text(balance.displayTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let window = shown.summary.lead?.window ?? shown.summary.balance {
                        AmountNotes(window: window, reading: reading, date: date, leadsWithRunway: shown.summary.lead == nil)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if provider.sharedXConnections != nil, let source = Provider(rawValue: provider.id) {
                SharedXPlanCaption(source: source)
            }
            let facts = UsageFacts.facts(for: shown.summary.lead?.window, pace: shown.summary.lead?.pace, plan: nil, checkedAt: nil, isStale: !provider.isLive, now: date)
            if !facts.isEmpty {
                Divider()
                UsageFactsGrid(facts: facts, columns: typeSize.isAccessibilitySize ? 1 : 2, labelFont: .footnote, valueFont: .subheadline.weight(.semibold), detailFont: .footnote, detailLines: 4, isStale: !provider.isLive, showsDividers: !typeSize.isAccessibilitySize)
            }
            if !qualifies { status(refresh) }
        }
    }

    private var shown: UsageBoard.Plan {
        guard let lead, lead.id != plan.summary.lead?.id,
              let limit = plan.summary.others.first(where: { $0.id == lead.id }) else { return plan }
        var result = plan
        result.summary.others = plan.summary.others.filter { $0.id != lead.id } + [plan.summary.lead].compactMap { $0 }
        result.summary.lead = limit
        result.summary.tracks = plan.tracks.flatMap { $0.contains(lead) ? $0 : nil }
        return result
    }

    private func trackBeside(_ window: RelayWindow) -> PlanLimit? {
        guard let tracks = shown.summary.tracks else { return nil }
        return shown.summary.others.first { $0.id != window.id && tracks.contains($0.window) }.map { limit in
            var calm = limit
            calm.isClose = false
            return calm
        }
    }

    private func status(_ refresh: RefreshPresentation) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            PlanOrigin(reading: reading, date: date, isLive: isLive && refresh.note == nil, namesDevice: true)
                .font(.footnote)
            if let cause = refresh.staleCause {
                Text(cause)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let note = refresh.note {
                Text(note)
                    .font(.footnote.weight(.medium))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var title: String? {
        if let plan = provider.plan, !plan.isEmpty { return plan }
        return switch provider.category {
        case "apiBalance": "Pay as you go"
        case "orgSpend": "Organization billing"
        default: nil
        }
    }
}

private struct AmountNotes: View {
    var window: RelayWindow
    var reading: MobileStore.Reading
    var date: Date
    var leadsWithRunway = false

    var body: some View {
        let provider = reading.provider
        let stale = !provider.isLive || window.isAwaitingReading(at: date) || provider.isIndividuallyStale(window, now: date)
        if let amount = window.amount.flatMap(ReadingText.amountDetail), amount != ReadingText.headline(window, now: date) {
            Text(amount)
                .font(.subheadline)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        if !stale, let forecast = Forecast.text(for: window, history: reading.history[window.id], checkedAt: provider.effectiveCheckedAt(for: window), now: date) {
            (leadsWithRunway ? Self.runway(forecast) : Self.forecast(forecast))
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let observed = RefreshPresentation.distinctCheck(for: window, in: provider) {
            Text(provider.isIndividuallyStale(window, now: date) ? ReadingText.lastKnown(observed, now: date) : "As of \(observed.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func runway(_ forecast: String) -> Text {
        let rate = " at this week's rate"
        guard forecast.hasSuffix(rate) else { return Self.forecast(forecast) }
        return Text("\(Text(forecast.dropLast(rate.count)).font(.title3.weight(.semibold)))\(Text(rate).foregroundStyle(.secondary))")
    }

    static func forecast(_ forecast: String) -> Text {
        let warning = ", over budget"
        guard forecast.hasSuffix(warning) else { return Text(forecast).foregroundStyle(.secondary) }
        let lead = Text(forecast.dropLast(warning.count)).foregroundStyle(.secondary)
        return Text("\(lead)\(Text(warning).foregroundStyle(TokenroomTokens.accentText))")
    }
}

private struct BalanceSummary: View {
    var window: RelayWindow
    var reading: MobileStore.Reading
    var date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HeadlineValue(ReadingText.headline(window, now: date), style: .title2, signStyle: .callout)
                .foregroundStyle(reading.provider.isLive ? .primary : .secondary)
            AmountNotes(window: window, reading: reading, date: date)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LimitRow: View {
    var limit: PlanLimit
    var reading: MobileStore.Reading
    var plan: UsageBoard.Plan
    var date: Date
    @ScaledMetric(relativeTo: .title3) private var gap = 3

    var body: some View {
        let provider = reading.provider
        let window = limit.window
        let lines = PlanLines(provider: provider, plan: plan, date: date)
        let stale = !limit.isCurrent
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    lines.title(window).fixedSize()
                    Spacer(minLength: 8)
                    amount.fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    lines.title(window)
                    amount
                }
            }
            MeterTrack(usedPercent: window.used, isStale: stale || limit.blockedBy != nil, paceMark: limit.pace?.elapsedFraction, height: 6,
                       isAwaitingReading: limit.isAwaiting, tint: provider.paceTone(for: window, pace: limit.pace, now: date).color())
                .accessibilityHidden(true)
            if let status = lines.status(limit, prominent: true) {
                (moment.map { Text("\(status)\(Text(" · \($0)").foregroundStyle(.secondary))") } ?? status)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AmountNotes(window: window, reading: reading, date: date)
        }
        .accessibilityElement(children: .combine)
    }

    private var moment: String? {
        guard !limit.isAwaiting, limit.isReached || limit.blockedBy != nil || limit.pace?.currentRunOut == nil,
              let end = limit.window.resetsAt, end > date else { return nil }
        let moment = Pace.shortMoment(end, now: date, timeZone: .current)
        return ReadingText.reset(limit.window, now: date)?.contains(moment) == true ? nil : moment
    }

    @ViewBuilder
    private var amount: some View {
        if limit.isAwaiting {
            Text("—").foregroundStyle(.secondary)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: gap) {
                HeadlineValue(WeeklyPair.remainingPercent(used: limit.window.used), style: .title3, signStyle: .footnote)
                    .foregroundStyle(PlanLines.ink(limit))
                Text("left")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(PlanLines.spokenAmount(limit))
        }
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
        .accessibilityValue(Sparkline.summary(history, unit: " used"))
    }
}
