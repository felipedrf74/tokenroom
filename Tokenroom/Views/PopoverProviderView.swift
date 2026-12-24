import SwiftUI

struct PopoverProviderView: View {
    var card: ProviderCard
    var style: PopoverStyle
    var showsDetails = false
    var rowIndex = 0
    var isDense = false
    var shortcut: Int? = nil
    var onOpen: () -> Void = {}
    @State private var isHovered = false

    private var reading: RelayProvider { card.reading }

    var body: some View {
        if let snapshot = card.status.snapshot, let primary = reading.primaryWindow {
            let window = card.limitingWindow ?? primary
            if showsDetails {
                detail(snapshot, window: window)
            } else if Self.usesStyledReading(card.status) {
                Button(action: onOpen) {
                    summary(window).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(rowBackground)
                .onHover { isHovered = $0 }
                .accessibilityLabel(summaryAccessibility(window))
                .accessibilityHint("Opens every limit and the last 7 days")
                .help(openHelp)
            } else {
                recoveryRow(window)
            }
        } else {
            stateRow
        }
    }

    private var openHelp: String {
        "Show \(card.title) details" + (shortcut.map { " (⌘\($0))" } ?? "")
    }

    @ViewBuilder
    private var rowBackground: some View {
        if style == .strata {
            let band = rowIndex.isMultiple(of: 2) ? TokenroomTokens.strataBandAlt : TokenroomTokens.strataBand
            band.overlay(Color.primary.opacity(isHovered ? 0.04 : 0))
        } else {
            Color.primary.opacity(isHovered ? 0.045 : 0)
        }
    }

    static func usesStyledReading(_ status: ProviderStatus) -> Bool {
        if case .expired = status { return false }
        return !status.isDisconnected && status.snapshot != nil
    }

    func summaryAccessibility(_ window: RelayWindow) -> String {
        if let pair = card.weeklyPair {
            return [card.pairedDescription(pair, primary: window), statusNote].compactMap { $0 }.joined(separator: ", ")
        }
        let awaiting = window.isAwaitingReading(at: card.date)
        let other = card.second(to: window)
        let otherUse = other.map { "\($0.displayTitle) \(ReadingText.usedPercentText($0))%" }
        let isOneLimit = otherUse != nil && attention == otherUse
        let second = other.map { limit in
            let summary = ReadingText.limitingSummary(limit, now: card.date)
            return isOneLimit ? "\(otherUse ?? "") used\(summary.dropFirst(limit.displayTitle.count))" : summary
        }
        return [card.title, card.showsSharedXPlan ? XSubscription.members : nil, awaiting ? nil : ReadingText.headline(window, now: card.date),
         window.isMetered && !awaiting ? "used" : nil,
         window.isMetered && !awaiting ? ReadingText.limitingSummary(window, now: card.date) : ReadingText.caption(window, now: card.date),
         isOneLimit ? nil : attention, second, paceWarning(window), statusNote].compactMap { $0 }.joined(separator: ", ")
    }

    private func paceWarning(_ window: RelayWindow) -> String? {
        guard reading.weeklyPair(now: card.date) == nil, visibleAttention(window) == nil, !isDimmed(window),
              let pace = pace(window), !pace.isProjected, pace.needsAttention else { return nil }
        if pace.verdict == .limitReached { return "Limit reached" }
        if let runOut = pace.currentRunOut { return PopoverInsights.mayRunOut(runOut, now: card.date) }
        return "Ahead of pace"
    }

    private var attention: String? {
        let shown = card.limitingWindow ?? reading.primaryWindow
        if let pair = reading.weeklyPair(now: card.date) {
            let otherLimits = pair.reachedWindows.filter { $0.id != shown?.id }
            return otherLimits.isEmpty ? nil : otherLimits.map { ReadingText.limitingSummary($0, now: card.date) }.joined(separator: " · ")
        }
        return ReadingText.attention(reading, now: card.date, lead: shown)
    }

    private func visibleAttention(_ window: RelayWindow) -> String? {
        guard let attention else { return nil }
        if reading.weeklyPair(now: card.date) != nil { return attention }
        if UsageRanking.limitWarning(for: reading, now: card.date) != nil {
            return UsageRanking.limitWarning(for: reading, excluding: window.id, now: card.date)
        }
        guard reading.quotaWindows.contains(where: { $0.isAwaitingReading(at: card.date) }) else { return nil }
        return attention == ReadingText.reset(window, now: card.date) ? nil : attention
    }

    private var statusNote: String? { compactNote?.text }

    private var compactNote: (symbol: String, text: String)? {
        ProviderCard.compactNote(card.status, provider: card.provider, checkedAt: card.checkedAt, now: card.date)
    }

    private func isDimmed(_ window: RelayWindow) -> Bool {
        card.status.isStale || window.isAwaitingReading(at: card.date)
    }

    private func tint(_ window: RelayWindow) -> Color {
        isDimmed(window) ? Color.secondary : TokenroomTokens.ink(remaining: window.isMetered ? 100 - window.used : 100, isStale: false)
    }

    private func pace(_ window: RelayWindow) -> Pace? {
        card.windowPaces[window.id] ?? (window.id == reading.primaryWindowID ? card.pace : nil)
    }

    private func paceMark(_ window: RelayWindow) -> Double? {
        isDimmed(window) ? nil : pace(window)?.elapsedFraction
    }

    private var ringSide: CGFloat { isDense ? 46 : 60 }
    private var nameSize: CGFloat { style == .orbit && !isDense ? 15 : 14 }
    private var markSize: CGFloat { style == .orbit ? 18 : (isDense ? 18 : 22) }
    private var rowInset: CGFloat {
        if isDense { return 8 }
        switch style {
        case .orbit, .strata: return 12
        case .aurora: return 11
        case .instrument, .classic: return 10
        }
    }
    private var rowSpacing: CGFloat { isDense ? 5 : (style == .strata ? 8 : 7) }
    private var meterHeight: CGFloat {
        switch style {
        case .strata: isDense ? 8 : 11
        case .aurora: 6
        default: isDense ? 6 : 7
        }
    }

    private func grid<Name: View, Value: View, Lines: View>(
        ring window: RelayWindow?, showsMeter: Bool = true,
        @ViewBuilder name: () -> Name, @ViewBuilder value: () -> Value, @ViewBuilder lines: () -> Lines
    ) -> some View {
        Group {
            if style == .orbit, showsMeter {
                HStack(spacing: 14) {
                    ring(window, side: ringSide, dimmed: window.map(isDimmed) ?? true, paceMark: window.flatMap(paceMark))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            name()
                            Spacer(minLength: 4)
                            value()
                        }
                        lines()
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: rowSpacing) {
                    HStack(spacing: 10) {
                        name()
                        Spacer(minLength: 4)
                        value()
                    }
                    if showsMeter {
                        meter(window, height: meterHeight)
                    }
                    VStack(alignment: .leading, spacing: 3) { lines() }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func meter(_ window: RelayWindow?, height: CGFloat) -> some View {
        PopoverMeter(style: style, used: window?.used ?? 0, isStale: window.map(isDimmed) ?? true, paceMark: window.flatMap(paceMark),
                     height: height, isAwaitingReading: window?.isAwaitingReading(at: card.date) ?? false)
    }

    private func summary(_ window: RelayWindow) -> some View {
        grid(ring: window, showsMeter: window.isMetered) {
            providerName
        } value: {
            if style != .orbit || !window.isMetered {
                headline(window, size: headlineSize(window))
                    .fixedSize(horizontal: window.isMetered, vertical: false)
                    .layoutPriority(1)
            }
            chevron
        } lines: {
            limitLines(window)
            summaryNote(window)
        }
    }

    private func headlineSize(_ window: RelayWindow) -> CGFloat {
        guard window.isMetered else { return isDense ? 16 : 18 }
        if isDense { return 18 }
        return style == .strata ? 25 : 23
    }

    @ViewBuilder private func limitLines(_ window: RelayWindow, showsSecond: Bool = true) -> some View {
        if card.showsSharedXPlan {
            Text(XSubscription.members)
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        LimitLine(window: window, now: card.date, isDimmed: isDimmed(window), isBlocked: card.isBlocked(window))
        if showsSecond, let second = card.second(to: window) {
            LimitLine(window: second, now: card.date, isDimmed: isDimmed(second), isBlocked: card.isBlocked(second), isLead: false)
        }
    }

    @ViewBuilder private func summaryNote(_ window: RelayWindow) -> some View {
        if let note = visibleAttention(window) {
            Text(note).font(.system(size: 12, weight: .medium))
                .foregroundStyle(UsageRanking.limitWarning(for: reading, now: card.date) == nil ? Color.secondary : TokenroomTokens.criticalText)
                .fixedSize(horizontal: false, vertical: true)
        } else if let warning = paceWarning(window) {
            Text(warning).font(.system(size: 12, weight: .medium))
                .foregroundStyle(PaceStyle.color(pace(window)?.concern ?? .tight))
                .fixedSize(horizontal: false, vertical: true)
        }
        if let statusNote {
            Text(statusNote).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func recoveryRow(_ window: RelayWindow) -> some View {
        let showsRing = style == .orbit && window.isMetered
        return grid(ring: window, showsMeter: window.isMetered) {
            providerName.allowsHitTesting(false).accessibilityHidden(true)
        } value: {
            if showsRing {
                recoveryAction
            } else {
                headline(window, size: headlineSize(window))
                    .fixedSize(horizontal: window.isMetered, vertical: false)
                    .layoutPriority(1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            chevron.allowsHitTesting(false)
        } lines: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(card.stateReason).font(.system(size: 12)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false).accessibilityHidden(true)
                if !showsRing {
                    Spacer(minLength: 0)
                    recoveryAction
                }
            }
            Group {
                limitLines(window, showsSecond: false)
                if let statusNote {
                    Text(statusNote).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .background {
            Button(action: onOpen) {
                rowBackground.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(recoveryAccessibility(window))
            .accessibilitySortPriority(1)
            .accessibilityHint("Shows the last reading and every limit")
            .help(openHelp)
        }
        .accessibilityElement(children: .contain)
        .onHover { isHovered = $0 }
    }

    private var recoveryAction: some View {
        card.stateActions.tint(TokenroomTokens.control)
    }

    private func recoveryAccessibility(_ window: RelayWindow) -> String {
        let isRead = !window.isAwaitingReading(at: card.date)
        let headline = isRead ? ReadingText.headline(window, now: card.date) + (window.isMetered ? " used" : "") : nil
        let limit = isRead && window.isMetered ? ReadingText.limitingSummary(window, now: card.date) : ReadingText.caption(window, now: card.date)
        return [card.title, card.stateReason, headline, limit, statusNote].compactMap { $0 }
            .map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.joined(separator: ", ")
    }

    private var stateRow: some View {
        grid(ring: nil) {
            providerName
        } value: {
            card.stateActions.tint(TokenroomTokens.control)
        } lines: {
            Text(card.stateReason).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .background { if style == .strata { rowBackground } }
        .accessibilityElement(children: .contain)
    }

    private var providerName: some View {
        HStack(spacing: style == .orbit ? 8 : 10) {
            ProviderMark(provider: card.provider, size: markSize, showsSharedXPlan: card.showsSharedXPlan)
            Text(card.title).font(.system(size: nameSize, weight: .semibold))
                .foregroundStyle(card.status.isStale ? Color.secondary : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary).accessibilityHidden(true)
    }

    private func headline(_ window: RelayWindow, size: CGFloat) -> some View {
        PopoverValue(text: ReadingText.headline(window, now: card.date), size: size, monospaced: style == .instrument)
            .foregroundStyle(tint(window)).lineLimit(1).minimumScaleFactor(0.65)
    }

    private func ring(_ window: RelayWindow?, side: CGFloat, dimmed: Bool, paceMark: Double? = nil) -> some View {
        let awaiting = window?.isAwaitingReading(at: card.date) ?? true
        let inset = max(3, side * 0.05)
        let text = window.map { ReadingText.headline($0, now: card.date) } ?? "—"
        return UsageRing(
            used: window?.used ?? 0,
            isStale: dimmed,
            label: text,
            lineWidth: side * 0.095,
            paceMark: paceMark,
            isAwaitingReading: awaiting,
            labelColor: dimmed ? Color.secondary : TokenroomTokens.ink(remaining: 100 - (window?.used ?? 0), isStale: false),
            labelDesign: .default,
            arcOpacity: dimmed ? TokenroomTokens.staleOpacity : 1
        )
        .frame(width: side - inset * 2, height: side - inset * 2)
        .padding(inset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window == nil ? "No reading" : (awaiting ? ReadingText.awaitingReading : "\(text) used"))
    }

    private func detail(_ snapshot: QuotaSnapshot, window: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if case .expired = card.status { recovery }
            hero(window)
            if card.showsSharedXPlan {
                SharedXPlanCaption(source: card.provider)
            }
            if let note = visibleAttention(window), !others(window).contains(where: { $0.used >= 100 || $0.isAwaitingReading(at: card.date) }) {
                Text(note).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let compactNote {
                Label(compactNote.text, systemImage: compactNote.symbol)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let facts = PopoverInsights.detailFacts(window: window, pace: pace(window), isStale: card.status.isStale, now: card.date)
            if !facts.isEmpty {
                UsageFactsGrid(facts: facts, labelFont: .system(size: 11),
                               valueFont: .system(size: 16, weight: .medium), detailFont: .system(size: 11),
                               spacing: 14, isStale: isDimmed(window), showsDividers: true)
            }
            let forecast = card.status.isStale ? nil : Forecast.text(for: window, history: card.weeks[window.id], checkedAt: card.checkedAt ?? snapshot.fetchedAt, now: card.date)
            if let forecast {
                Label(forecast, systemImage: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            }
            let others = others(window)
            if !others.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    sectionTitle(others.count == 1 ? "Other limit" : "Other limits")
                    ForEach(others) { otherLimit($0) }
                }
            }
            if let charted = chartedWindow(window), let history = card.weeks[charted.id] {
                Divider()
                historyChart(history, window: charted, isLead: charted.id == window.id)
            }
            UsageBreakdown(provider: reading, date: card.date, estimatedWindowID: forecast == nil ? nil : window.id)
            if let banked = snapshot.availableBanked(at: card.date) {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Label(ReadingText.banked(banked, now: card.date), systemImage: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .medium))
                    Text("Use one in \(card.provider.toolName) to reset a limit early.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach(Array(banked.expiries.filter { $0 > card.date }.sorted().enumerated()), id: \.offset) { _, expiry in
                        Text("Expires \(expiry.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            if let extra = snapshot.extra, let text = ReadingText.extra(extra) {
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            metadata(snapshot)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recovery: some View {
        HStack(spacing: 10) {
            Text(card.stateReason).font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            card.stateActions.tint(TokenroomTokens.control)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func others(_ window: RelayWindow) -> [RelayWindow] {
        let quotas = reading.quotaWindows
        let source = quotas.contains { $0.id == window.id } ? quotas : reading.windows
        return source.filter { $0.id != window.id }
    }

    private func chartedWindow(_ window: RelayWindow) -> RelayWindow? {
        ([window] + (reading.primaryWindow.map { [$0] } ?? [])).first { $0.isMetered && card.weeks[$0.id]?.isEmpty == false }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func hero(_ window: RelayWindow) -> some View {
        if !window.isMetered {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.provider.category == .apiBalance ? "Pay as you go" : window.displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                headline(window, size: 32)
                if card.provider.category == .apiBalance {
                    Text(window.displayTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        } else if style == .orbit || style == .aurora {
            HStack(spacing: 18) {
                ring(window, side: 96, dimmed: isDimmed(window), paceMark: paceMark(window))
                VStack(alignment: .leading, spacing: 3) {
                    Text(window.displayTitle).font(.system(size: 13)).foregroundStyle(.secondary)
                    remaining(window, size: 24)
                    resetLine(window)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(window.displayTitle).font(.system(size: 13)).foregroundStyle(.secondary)
                    .padding(.bottom, -6)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    headline(window, size: 42)
                    if !window.isAwaitingReading(at: card.date) {
                        Text("used").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    remaining(window, size: 20)
                }
                meter(window, height: style == .strata ? 12 : 9)
                resetLine(window)
            }
        }
    }

    @ViewBuilder private func remaining(_ window: RelayWindow, size: CGFloat) -> some View {
        if let left = PopoverInsights.remaining(window, now: card.date) {
            VStack(alignment: .leading, spacing: 0) {
                Text(left)
                    .font(.system(size: size, weight: .semibold, design: style == .instrument ? .monospaced : .default).monospacedDigit())
                    .foregroundStyle(tint(window))
                if card.status.isStale {
                    Text("at last check").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func resetLine(_ window: RelayWindow) -> some View {
        if let reset = PopoverInsights.exactReset(window, now: card.date) {
            Text(reset).font(.system(size: 13).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func level(for history: UsageHistory, window: RelayWindow) -> Color? {
        guard !isDimmed(window), let latest = history.points.last?.used else { return nil }
        guard abs(latest - window.used) <= 5 else { return nil }
        return TokenroomTokens.usageColor(usedPercent: window.used, isStale: false)
    }

    private func historyChart(_ history: UsageHistory, window: RelayWindow, isLead: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle("Last 7 days")
                Spacer()
                Text(isLead ? "Quota used" : "\(window.displayTitle) quota used").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                VStack(alignment: .trailing) {
                    Text("100%")
                    Spacer()
                    Text("0%")
                }.font(.system(size: 10)).foregroundStyle(.secondary)
                Sparkline(history: history, level: level(for: history, window: window))
            }.frame(height: 54)
            Text(Sparkline.summary(history)).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.displayTitle) quota used over the last 7 days")
        .accessibilityValue(Sparkline.summary(history))
    }

    private func otherLimit(_ window: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.displayTitle).font(.system(size: 13))
                Spacer()
                headline(window, size: 17)
            }
            if window.isMetered {
                meter(window, height: style == .strata ? 10 : 6)
                LimitLine(window: window, now: card.date, isDimmed: isDimmed(window), isBlocked: card.isBlocked(window), isLead: false,
                          text: PopoverInsights.exactReset(window, now: card.date) ?? "No reset time")
            }
            if !isDimmed(window), let pace = pace(window), pace.needsAttention, pace.verdict != .limitReached {
                Text(pace.caption(now: card.date)).font(.system(size: 12, weight: .medium)).foregroundStyle(PaceStyle.color(pace.concern))
            }
        }.accessibilityElement(children: .combine)
    }

    private func metadata(_ snapshot: QuotaSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if snapshot.planLabel != nil || ProviderCard.sourceCaption(snapshot) != nil || ProviderCard.readsUnofficially(card.provider, snapshot: snapshot) { Divider() }
            if let plan = snapshot.planLabel { Text("Plan · \(plan)") }
            if let source = ProviderCard.sourceCaption(snapshot) { Text(source) }
            if ProviderCard.readsUnofficially(card.provider, snapshot: snapshot) {
                Text("Unofficial: read from the same endpoint \(card.provider.toolName) uses. It can change without notice.")
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
