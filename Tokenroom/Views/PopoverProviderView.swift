import SwiftUI

struct PopoverProviderView: View {
    var card: ProviderCard
    var style: PopoverStyle
    var showsDetails = false
    var rowIndex = 0
    var onOpen: () -> Void = {}
    @State private var isHovered = false

    private var reading: RelayProvider {
        RelayProvider(provider: card.provider, status: card.status, checkedAt: card.checkedAt)
    }

    var body: some View {
        if Self.usesStyledReading(card.status), let snapshot = card.status.snapshot, let window = reading.primaryWindow {
            if showsDetails {
                detail(snapshot, window: window)
            } else {
                let shownWindow = card.limitingWindow ?? window
                Button(action: onOpen) {
                    summary(shownWindow)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(rowBackground)
                .onHover { isHovered = $0 }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(summaryAccessibility(shownWindow))
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens usage insights and every limit")
                .help("Show \(card.title) details")
            }
        } else if style != .classic, !showsDetails, case .expired(let hint, _?) = card.status {
            expiredRow(hint: hint)
        } else {
            plainCard
        }
    }

    private var plainCard: ProviderCard {
        var plain = card
        plain.isPlain = style != .classic
        return plain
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

    private func expiredRow(hint: String) -> some View {
        let window = reading.primaryWindow
        return VStack(alignment: .leading, spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 14) {
                    if let window, window.isMetered, style == .orbit {
                        ring(window, side: 60, dimmed: true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        providerName(size: 14, icon: 20)
                        Text(hint).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let statusNote {
                            Text([window?.displayTitle, statusNote].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if let window {
                            Text("\(window.displayTitle) · last reading")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if let window, style != .orbit || !window.isMetered {
                        PopoverValue(text: ReadingText.headline(window, now: card.date), size: window.isMetered ? 24 : 18, monospaced: style == .instrument)
                            .foregroundStyle(.secondary)
                    }
                    chevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the last reading and every limit")
            card.signInControls
                .tint(TokenroomTokens.control)
                .padding(.leading, reading.primaryWindow?.isMetered == true && style == .orbit ? 74 : 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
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
        return [card.title, card.showsSharedXPlan ? XSubscription.members : nil, awaiting ? nil : ReadingText.headline(window, now: card.date),
         window.isMetered && !awaiting ? "used" : nil, card.limitingSummary ?? ReadingText.caption(window, now: card.date),
         attention, primaryPaceWarning(window), statusNote].compactMap { $0 }.joined(separator: ", ")
    }

    private func primaryPaceWarning(_ window: RelayWindow) -> String? {
        guard reading.weeklyPair(now: card.date) == nil, attention == nil, !isDimmed(window), let pace = card.windowPaces[window.id] ?? (window.id == reading.primaryWindowID ? card.pace : nil), !pace.isProjected, pace.needsAttention else { return nil }
        if pace.verdict == .limitReached { return "Limit reached" }
        if let runOut = pace.currentRunOut { return "May run out at \(Pace.shortMoment(runOut, now: card.date, timeZone: .current))" }
        return "Ahead of pace"
    }

    private var attention: String? {
        let shown = showsDetails ? reading.primaryWindow : card.limitingWindow ?? reading.primaryWindow
        if let pair = reading.weeklyPair(now: card.date) {
            let otherLimits = pair.reachedWindows.filter { $0.id != shown?.id }
            return otherLimits.isEmpty ? nil : otherLimits.map { ReadingText.limitingSummary($0, now: card.date) }.joined(separator: " · ")
        }
        return ReadingText.attention(reading, now: card.date, lead: shown)
    }

    private var statusNote: String? {
        ProviderCard.compactNote(card.status, provider: card.provider, checkedAt: card.checkedAt, now: card.date)?.text
    }

    private func isDimmed(_ window: RelayWindow) -> Bool {
        card.status.isStale || window.isAwaitingReading(at: card.date)
    }

    private func tint(_ window: RelayWindow) -> Color {
        isDimmed(window) ? Color.secondary : TokenroomTokens.ink(remaining: window.isMetered ? 100 - window.used : 100, isStale: false)
    }

    @ViewBuilder private func summary(_ window: RelayWindow) -> some View {
        let captionText = ReadingText.caption(window, now: card.date)
        if style == .orbit, window.isMetered {
            HStack(spacing: 14) {
                ring(window, side: 60, paceMark: listPace(window))
                let hasSparkline = !card.showsSharedXPlan && (card.weeks[window.id]?.isEmpty == false)
                if hasSparkline, let history = card.weeks[window.id] {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            orbitRowText(window, caption: captionText, unwrapped: true)
                            Spacer(minLength: 0)
                            Sparkline(history: history, level: level(for: history, window: window))
                                .frame(width: 48, height: 22)
                                .accessibilityHidden(true)
                        }
                        orbitRowText(window, caption: captionText, unwrapped: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    orbitRowText(window, caption: captionText, unwrapped: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                chevron
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 20)
        } else {
            VStack(alignment: .leading, spacing: style == .strata ? 8 : 7) {
                HStack(spacing: 10) {
                    providerName(size: 14, icon: 22)
                    Spacer(minLength: 4)
                    headline(window, size: window.isMetered ? (style == .strata ? 25 : 23) : 18)
                        .fixedSize(horizontal: window.isMetered, vertical: false)
                        .layoutPriority(1)
                    chevron
                }
                if window.isMetered {
                    PopoverMeter(style: style, used: window.used, isStale: isDimmed(window), paceMark: listPace(window),
                                 height: style == .strata ? 11 : (style == .aurora ? 6 : 7),
                                 isAwaitingReading: window.isAwaitingReading(at: card.date))
                }
                let caption = Text(captionText)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let pair = reading.weeklyPair(now: card.date) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            caption.fixedSize()
                            Spacer(minLength: 0)
                            card.balance(pair).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            caption
                            card.balance(pair)
                        }
                    }
                } else {
                    caption
                }
                summaryNote(window)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, style == .strata ? 12 : (style == .aurora ? 11 : 10))
        }
    }

    private func orbitRowText(_ window: RelayWindow, caption: String, unwrapped: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                ProviderMark(provider: card.provider, size: 18, showsSharedXPlan: card.showsSharedXPlan)
                Text(card.title).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(card.status.isStale ? Color.secondary : Color.primary)
                    .lineLimit(unwrapped ? 1 : 2)
                    .fixedSize(horizontal: unwrapped, vertical: true)
            }
            if card.showsSharedXPlan {
                Text(XSubscription.members)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(unwrapped ? 1 : 2)
                    .fixedSize(horizontal: unwrapped, vertical: true)
            }
            Text(caption)
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .lineLimit(unwrapped ? 1 : 2)
                .fixedSize(horizontal: unwrapped, vertical: true)
            if let pair = reading.weeklyPair(now: card.date) {
                card.balance(pair).fixedSize(horizontal: unwrapped, vertical: true)
            }
            summaryNote(window, singleLine: unwrapped)
        }
    }

    private func listPace(_ window: RelayWindow) -> Double? {
        isDimmed(window) ? nil : (card.windowPaces[window.id] ?? (window.id == reading.primaryWindowID ? card.pace : nil))?.elapsedFraction
    }

    @ViewBuilder private func summaryNote(_ window: RelayWindow, singleLine: Bool = false) -> some View {
        if let attention, attention != ReadingText.reset(window, now: card.date) {
            Text(attention).font(.system(size: 12, weight: .medium))
                .foregroundStyle(UsageRanking.limitWarning(for: reading, now: card.date) == nil ? Color.secondary : TokenroomTokens.criticalText)
                .lineLimit(singleLine ? 1 : nil)
                .fixedSize(horizontal: singleLine, vertical: true)
        } else if let warning = primaryPaceWarning(window) {
            Text(warning).font(.system(size: 12, weight: .medium))
                .foregroundStyle(TokenroomTokens.accentText)
                .lineLimit(singleLine ? 1 : nil)
                .fixedSize(horizontal: singleLine, vertical: true)
        }
        if let statusNote {
            Text(statusNote).font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(singleLine ? 1 : nil)
                .fixedSize(horizontal: singleLine, vertical: true)
        }
    }

    private func providerName(size: CGFloat, icon: CGFloat) -> some View {
        HStack(spacing: 10) {
            ProviderMark(provider: card.provider, size: icon, showsSharedXPlan: card.showsSharedXPlan)
            Text(card.title).font(.system(size: size, weight: .semibold))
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

    private func ring(_ window: RelayWindow, side: CGFloat, dimmed: Bool = false, paceMark: Double? = nil) -> some View {
        let dimmed = dimmed || isDimmed(window)
        let awaiting = window.isAwaitingReading(at: card.date)
        let inset = max(3, side * 0.05)
        let color = dimmed ? Color.secondary : TokenroomTokens.ink(remaining: 100 - window.used, isStale: false)
        return UsageRing(
            used: window.used,
            isStale: dimmed,
            label: ReadingText.headline(window, now: card.date),
            lineWidth: side * 0.095,
            paceMark: paceMark,
            isAwaitingReading: awaiting,
            labelColor: color,
            labelDesign: .default
        )
        .frame(width: side - inset * 2, height: side - inset * 2)
        .padding(inset)
        .opacity(dimmed ? TokenroomTokens.staleOpacity : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(awaiting ? ReadingText.awaitingReading : "\(ReadingText.headline(window, now: card.date)) used")
    }

    private func detail(_ snapshot: QuotaSnapshot, window: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            hero(window)
            if card.showsSharedXPlan {
                SharedXPlanCaption(source: card.provider)
            }
            if let attention, attention != ReadingText.reset(window, now: card.date) {
                Text(attention).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(UsageRanking.limitWarning(for: reading, now: card.date) == nil ? Color.secondary : TokenroomTokens.criticalText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let statusNote {
                Label(statusNote, systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let facts = PopoverInsights.facts(window: window, isStale: card.status.isStale, now: card.date)
            if !facts.isEmpty {
                UsageFactsGrid(facts: facts, labelFont: .system(size: 11),
                               valueFont: .system(size: 20, weight: .medium), detailFont: .system(size: 11),
                               spacing: 14, isStale: isDimmed(window), showsDividers: true)
            }
            if window.isMetered, let history = card.weeks[window.id], !history.isEmpty {
                historyChart(history, window: window)
            }
            if !card.status.isStale, let forecast = Forecast.text(for: window, history: card.weeks[window.id], checkedAt: card.checkedAt ?? snapshot.fetchedAt, now: card.date) {
                if !window.isMetered {
                    Divider().opacity(0.6)
                }
                Label(forecast, systemImage: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            }
            if !window.isAwaitingReading(at: card.date), let pace = card.pace {
                paceComparison(window, pace: pace)
            }
            ForEach(reading.windows.dropFirst()) { secondary in
                Divider()
                secondaryWindow(secondary)
            }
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
        .padding(.top, 14)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func hero(_ window: RelayWindow) -> some View {
        if style == .orbit || style == .aurora, window.isMetered {
            HStack(spacing: 18) {
                ring(window, side: 96, paceMark: listPace(window))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(window.displayTitle) used").font(.system(size: 13)).foregroundStyle(.secondary)
                    if let reset = ReadingText.reset(window, now: card.date) {
                        Text(reset.capitalizedFirst).font(.system(size: 15, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else if !window.isMetered {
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
        } else {
            VStack(alignment: .leading, spacing: 10) {
                headline(window, size: 42)
                PopoverMeter(style: style, used: window.used, isStale: isDimmed(window), paceMark: listPace(window), height: style == .strata ? 12 : 9,
                             isAwaitingReading: window.isAwaitingReading(at: card.date))
                Text(ReadingText.caption(window, now: card.date)).font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func paceComparison(_ window: RelayWindow, pace: Pace) -> some View {
        if pace.isProjected {
            Text(pace.caption(now: card.date)).font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        } else if !card.status.isStale {
            let heroShowsLinearMeter = (style == .instrument || style == .strata) && window.isMetered
            VStack(alignment: .leading, spacing: heroShowsLinearMeter ? 5 : 9) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Usage vs. time").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(pace.caption(now: card.date)).font(.system(size: 12, weight: pace.needsAttention ? .medium : .regular))
                        .foregroundStyle(pace.needsAttention ? TokenroomTokens.accentText : Color.secondary)
                }
                if !heroShowsLinearMeter {
                    PopoverMeter(style: style, used: window.used, isStale: false, paceMark: pace.elapsedFraction, height: 7)
                }
                Text(PopoverInsights.paceSummary(pace))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .help(PopoverInsights.paceDetail(pace))
                if pace.runsOutAt != nil {
                    Text("Estimated at this pace; usage may change.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func level(for history: UsageHistory, window: RelayWindow) -> Color? {
        guard !isDimmed(window), let latest = history.points.last?.used else { return nil }
        guard abs(latest - window.used) <= 5 else { return nil }
        return TokenroomTokens.usageColor(usedPercent: window.used, isStale: false)
    }

    private func historyChart(_ history: UsageHistory, window: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Last 7 days").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Quota used").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                VStack {
                    Text("100%")
                    Spacer()
                    Text("0%")
                }.font(.system(size: 9)).foregroundStyle(.secondary)
                Sparkline(history: history, level: level(for: history, window: window))
            }.frame(height: 54)
            Text(Sparkline.summary(history)).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Quota used over the last 7 days")
        .accessibilityValue(Sparkline.summary(history))
    }

    private func secondaryWindow(_ window: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(window.displayTitle).font(.system(size: 13, weight: .medium))
                Spacer()
                headline(window, size: 18)
            }
            if window.isMetered {
                PopoverMeter(style: style, used: window.used, isStale: isDimmed(window),
                             paceMark: isDimmed(window) ? nil : card.windowPaces[window.id]?.elapsedFraction, height: style == .strata ? 10 : 7,
                             isAwaitingReading: window.isAwaitingReading(at: card.date))
            }
            if let reset = ReadingText.reset(window, now: card.date) {
                Text(reset.capitalizedFirst).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if !isDimmed(window), let pace = card.windowPaces[window.id] {
                Text(pace.caption(now: card.date)).font(.system(size: 12)).foregroundStyle(.secondary)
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
