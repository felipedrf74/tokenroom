import SwiftUI

struct ProviderCard: View {
    var provider: Provider
    var status: ProviderStatus
    var checkedAt: Date?
    var pace: Pace?
    var windowPaces: [String: Pace] = [:]
    var weeks: [String: UsageHistory] = [:]
    var isExpanded = false
    var isCompact = false
    var onToggleExpanded: (() -> Void)? = nil
    var signInPhase: SignInCoordinator.Phase = .idle
    var onSignIn: () -> Void = {}
    var onCancelSignIn: () -> Void = {}
    var onInstall: () -> Void = {}
    var date: Date = .now
    var isPlain = false
    var showsSharedXPlan = false
    var usageTitle: String? = nil

    var title: String { usageTitle ?? provider.displayName }
    @State private var isHovered = false

    var body: some View {
        if isCompact, !isExpanded, let snapshot = compactSnapshot {
            compactRow(snapshot)
        } else {
            fullCard
        }
    }

    var weeklyPair: WeeklyPair? {
        RelayProvider(provider: provider, status: status, checkedAt: checkedAt).weeklyPair(now: date)
    }

    func pairedDescription(_ pair: WeeklyPair, primary: RelayWindow) -> String {
        var windows = pair.reachedWindows + [pair.other]
        if !primary.isAwaitingReading(at: date), !windows.contains(where: { $0.id == primary.id }) { windows.insert(primary, at: 0) }
        let reading = RelayProvider(provider: provider, status: status, checkedAt: checkedAt)
        let pending = reading.pendingQuotas(now: date).map { ReadingText.caption($0, now: date) }
        let summaries = windows.map { ReadingText.limitingSummary($0, now: date) }
        return ([title] + pending + summaries).joined(separator: ", ") + (pair.hasBlockedBalance ? ", balance locked" : "")
    }

    func balance(_ pair: WeeklyPair, size: CGFloat = 12) -> some View {
        HStack(spacing: 3) {
            Text(pair.balanceTitle)
            if pair.hasBlockedBalance { Image(systemName: "lock.fill") }
            Text(pair.leftText).monospacedDigit()
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(TokenroomTokens.ink(remaining: 100 - pair.other.used, isStale: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pair.other.displayTitle) \(pair.leftText)" + pair.blockNote)
    }

    private func reachedRows(_ pair: WeeklyPair, excluding primary: String?, size: CGFloat) -> some View {
        ForEach(pair.reachedWindows.filter { $0.id != primary }) { window in
            let time = window.resetsAt.map { " · ↻ " + UsageFacts.countdown(to: $0, now: date) } ?? ""
            Text("\(window.displayTitle) 100%\(time)")
                .font(.system(size: size, weight: .medium).monospacedDigit())
                .foregroundStyle(TokenroomTokens.criticalText)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(ReadingText.limitingSummary(window, now: date))
        }
    }

    private var limitWarning: String? {
        UsageRanking.limitWarning(for: RelayProvider(provider: provider, status: status, checkedAt: checkedAt), now: date)
    }

    var limitingWindow: RelayWindow? {
        let reading = RelayProvider(provider: provider, status: status, checkedAt: checkedAt)
        let close = UsageTiles.closeWindows(in: reading, paces: reading.windows.map { windowPaces[$0.id] }, now: date)
        return UsageTiles.limitingWindow(in: reading, close: close, sharedX: showsSharedXPlan, now: date)
    }

    var limitingSummary: String? {
        limitingWindow.map { ReadingText.limitingSummary($0, now: date) }
    }

    private var secondaryLimitingSummary: String? {
        guard let window = limitingWindow,
              window.id != status.snapshot?.windows.first?.id
        else { return nil }
        return ReadingText.limitingSummary(window, now: date)
    }

    private var attention: String? {
        if let secondaryLimitingSummary { return secondaryLimitingSummary }
        let reading = RelayProvider(provider: provider, status: status, checkedAt: checkedAt)
        return ReadingText.attention(reading, now: date, lead: reading.primaryWindow)
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            switch status {
            case .loading:
                header(percent: nil, remaining: 100, stale: false)
                caption("Refreshing…")
            case .live(let snapshot), .stale(let snapshot):
                snapshotBlock(snapshot, stale: status.isStale)
            case .signedOut(let hint):
                header(percent: nil, remaining: 100, stale: false)
                caption(hint)
                signInControls
            case .expired(let hint, let cached):
                if let cached {
                    snapshotBlock(cached, stale: true)
                } else {
                    header(percent: nil, remaining: 100, stale: false)
                }
                caption(hint)
                signInControls
            case .notEntitled(let hint):
                header(percent: nil, remaining: 100, stale: false)
                caption(hint)
            case .rateLimited(let until, let cached):
                if let cached {
                    snapshotBlock(cached, stale: true)
                } else {
                    header(percent: nil, remaining: 100, stale: false)
                }
                caption(Self.rateLimitedText(provider, until: until))
            case .unreachable(let cached):
                if let cached {
                    snapshotBlock(cached, stale: true)
                } else {
                    header(percent: nil, remaining: 100, stale: false)
                    caption("Couldn't reach \(provider.displayName).")
                    signInControls
                }
            case .unreadable(let cached):
                if let cached {
                    snapshotBlock(cached, stale: true)
                } else {
                    header(percent: nil, remaining: 100, stale: false)
                }
                caption(Self.unreadableText(provider))
            }
        }
        .padding(.horizontal, isPlain ? 20 : TokenroomTokens.cardPadding)
        .padding(.vertical, isPlain ? 10 : TokenroomTokens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if !isPlain { cardSurface(cornerRadius: 10) } }
        .onHover { isHovered = onToggleExpanded != nil && $0 }
    }

    private func cardSurface(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(isHovered ? 0.065 : 0.04))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5)
            }
    }

    private var compactSnapshot: QuotaSnapshot? {
        switch status {
        case .live(let snapshot), .stale(let snapshot), .rateLimited(_, let snapshot?), .unreachable(let snapshot?), .unreadable(let snapshot?):
            snapshot
        default:
            nil
        }
    }

    func compactDescription(_ snapshot: QuotaSnapshot) -> String {
        let primary = snapshot.windows.first.map(RelayWindow.init)
        let awaiting = primary?.isAwaitingReading(at: date) == true
        let live = !status.isStale && !awaiting
        let note = Self.compactNote(status, provider: provider, checkedAt: checkedAt, now: date)?.text
        if live, let pair = weeklyPair, let primary {
            let warning = pace.flatMap { $0.needsAttention && $0.verdict != .limitReached ? $0.caption(now: date) : nil }
            return [pairedDescription(pair, primary: primary), warning, note].compactMap { $0 }.joined(separator: ", ")
        }
        let value = awaiting ? ReadingText.awaitingReading : headlineValue(snapshot) ?? "—"
        let detail = attention ?? (live ? compactReset(snapshot)?.full : nil)
        return [title, value, detail, note, live ? pace?.caption(now: date) : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func compactRow(_ snapshot: QuotaSnapshot) -> some View {
        let stale = status.isStale
        let awaiting = snapshot.windows.first.map { RelayWindow($0).isAwaitingReading(at: date) } ?? false
        let meterStale = stale || awaiting
        let metered = snapshot.windows.first?.isMetered ?? true
        let value = headlineValue(snapshot) ?? "—"
        let pair = meterStale ? nil : weeklyPair
        let note = Self.compactNote(status, provider: provider, checkedAt: checkedAt, now: date)
        return Button {
            onToggleExpanded?()
        } label: {
            HStack(spacing: 8) {
                ProviderMark(provider: provider, size: 20, showsSharedXPlan: showsSharedXPlan)
                VStack(alignment: .leading, spacing: 1) {
                    if let pair {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(title).font(.system(size: 12, weight: .semibold))
                                balance(pair, size: 10)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(title).font(.system(size: 12, weight: .semibold))
                                balance(pair, size: 10)
                            }
                        }
                    } else {
                        Text(title).font(.system(size: 12, weight: .semibold))
                    }
                    if let pair {
                        Text(primaryCaption(snapshot)).font(.system(size: 10)).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        reachedRows(pair, excluding: snapshot.windows.first?.id, size: 10)
                    } else if let attention {
                        Text(attention).font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(limitWarning == nil ? Color.secondary : TokenroomTokens.criticalText)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    } else if let reset = compactReset(snapshot) {
                        ViewThatFits(in: .horizontal) {
                            Text(reset.full)
                            Text(reset.short)
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                }
                    .foregroundStyle(stale ? Color.secondary : Color.primary)
                    .lineLimit(1)
                    .frame(width: 166, alignment: .leading)
                if metered {
                    MeterTrack(
                        usedPercent: snapshot.usedPercent,
                        remaining: snapshot.remainingPercent,
                        isStale: meterStale,
                        paceMark: awaiting ? nil : pace?.elapsedFraction,
                        height: 6,
                        isAwaitingReading: awaiting
                    )
                } else {
                    Spacer(minLength: 0)
                }
                Color.clear
                    .frame(width: 10, height: 10)
                    .overlay {
                        if !meterStale, let pace, pace.needsAttention {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(paceColor(pace))
                                .help(pace.caption())
                        }
                    }
                if let note {
                    Image(systemName: note.symbol)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .help(note.text)
                }
                HeadlineValue(value, size: 13.5, weight: .semibold)
                    .foregroundStyle(meterStale ? Color.secondary : TokenroomTokens.ink(remaining: metered ? snapshot.remainingPercent : 100, isStale: false))
                    .lineLimit(1)
                    .frame(minWidth: 44, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(cardSurface(cornerRadius: 8))
        .onHover { isHovered = $0 }
        .help("Show details")
        .accessibilityLabel(compactDescription(snapshot))
        .accessibilityHint("Shows every window and the last 7 days")
    }

    private func compactReset(_ snapshot: QuotaSnapshot) -> (full: String, short: String)? {
        guard let primary = snapshot.windows.first, let resetsAt = primary.resetsAt, resetsAt > date else { return nil }
        let short = "resets in \(UsageFacts.countdown(to: resetsAt, now: date))"
        return (ReadingText.caption(RelayWindow(primary), now: date), short)
    }

    static func compactNote(_ status: ProviderStatus, provider: Provider, checkedAt: Date?, now: Date = .now) -> (symbol: String, text: String)? {
        switch status {
        case .rateLimited(let until, .some):
            return ("hourglass", rateLimitedText(provider, until: until))
        case .unreadable(.some):
            return ("exclamationmark.triangle", unreadableText(provider))
        case .stale(let snapshot), .unreachable(let snapshot?), .expired(_, let snapshot?):
            return ("clock.arrow.circlepath", lastGoodText(checkedAt ?? snapshot.fetchedAt, now: now))
        default:
            return nil
        }
    }

    static func unreadableText(_ provider: Provider) -> String {
        "Couldn't read \(provider.displayName)'s response. Its format may have changed."
    }

    static func rateLimitedText(_ provider: Provider, until: Date) -> String {
        "Couldn't refresh. \(provider.displayName) asked to wait until \(until.formatted(date: .omitted, time: .shortened))."
    }

    static func lastGoodText(_ checkedAt: Date?, now: Date = .now) -> String {
        "Last good reading, \(RelativeTime.ago(checkedAt, now: now))."
    }

    @ViewBuilder
    var signInControls: some View {
        if isWorking {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for \(provider.installToolName)…")
                    .font(.system(size: TokenroomTokens.captionSize))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Cancel", action: onCancelSignIn)
                    .buttonStyle(.plain)
                    .font(.system(size: TokenroomTokens.captionSize, weight: .medium))
            }
        } else if let install = installState {
            HStack(spacing: 8) {
                Button("Install \(install.tool)") {
                    onInstall()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Try Again", action: onSignIn)
                    .buttonStyle(.plain)
                    .font(.system(size: TokenroomTokens.captionSize, weight: .medium))
            }
        } else {
            Button(provider.signInTitle, action: onSignIn)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(provider.signInHint)
        }
        if case .failed(let active, let message) = signInPhase, active == provider {
            caption(message)
        }
    }

    private var isWorking: Bool {
        if case .running(let active) = signInPhase {
            return active == provider
        }
        return false
    }

    private var installState: (tool: String, url: URL)? {
        if case .needsInstall(let active, let tool, let url) = signInPhase, active == provider {
            return (tool, url)
        }
        return nil
    }

    @ViewBuilder
    private func snapshotBlock(_ snapshot: QuotaSnapshot, stale: Bool) -> some View {
        let awaiting = snapshot.windows.first.map { RelayWindow($0).isAwaitingReading(at: date) } ?? false
        let pair = isExpanded || stale || awaiting ? nil : weeklyPair
        if let primary = snapshot.windows.first, !primary.isMetered {
            toggleable {
                header(value: headlineValue(snapshot), remaining: 100, stale: stale || awaiting)
            }
            caption(awaiting ? "Reset · awaiting reading" : primary.displayTitle)
            if !stale, let forecast = Forecast.text(for: primary, history: weeks[primary.id], checkedAt: checkedAt ?? snapshot.fetchedAt, now: date) {
                caption(forecast)
            }
        } else {
            toggleable {
                VStack(alignment: .leading, spacing: 7) {
                    header(value: headlineValue(snapshot), remaining: snapshot.remainingPercent, stale: stale || awaiting)
                    MeterTrack(
                        usedPercent: snapshot.usedPercent,
                        remaining: snapshot.remainingPercent,
                        isStale: stale || awaiting,
                        paceMark: awaiting ? nil : pace?.elapsedFraction,
                        isAwaitingReading: awaiting
                    )
                }
            }
            if let pair {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        caption(primaryCaption(snapshot)).fixedSize()
                        Spacer(minLength: 0)
                        balance(pair).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        caption(primaryCaption(snapshot))
                        balance(pair)
                    }
                }
            } else {
                caption(isExpanded && !awaiting ? snapshot.primaryTitle : primaryCaption(snapshot))
            }
            if !stale, let primary = snapshot.windows.first, let forecast = Forecast.text(for: primary, history: weeks[primary.id], checkedAt: checkedAt ?? snapshot.fetchedAt, now: date) {
                caption(forecast)
            }
        }
        if !isExpanded, !stale, !awaiting, let pace, isPlain || Self.classicShowsPace(pace, limitWarning: limitWarning) {
            Text(pace.caption())
                .font(.system(size: TokenroomTokens.captionSize, weight: pace.needsAttention ? .medium : .regular))
                .foregroundStyle(paceColor(pace))
                .fixedSize(horizontal: false, vertical: true)
        }
        if let pair {
            reachedRows(pair, excluding: snapshot.windows.first?.id, size: TokenroomTokens.captionSize)
        } else if !stale, let warning = limitWarning ?? (isExpanded ? nil : secondaryLimitingSummary) {
            Text(warning).font(.system(size: TokenroomTokens.captionSize, weight: .semibold))
                .foregroundStyle(limitWarning != nil ? TokenroomTokens.criticalText : TokenroomTokens.accentText)
        }
        if isExpanded {
            expandedDetails(snapshot, stale: stale)
        } else if isPlain {
            let others = extraWindows(snapshot)
            if !others.isEmpty {
                caption(others.prefix(3).map { windowSummary($0) }.joined(separator: " · "))
            }
            if let banked = snapshot.availableBanked(at: date) {
                caption(Self.bankedText(banked, now: date))
            }
            let plan = snapshot.planLabel.flatMap { $0 == snapshot.primaryTitle ? nil : $0 }
            let beyond = snapshot.extra.flatMap { Self.extraText($0) }
            if plan != nil || beyond != nil {
                caption([beyond, plan].compactMap(\.self).joined(separator: " · "))
            }
        }
        if let source = Self.sourceCaption(snapshot) {
            caption(source)
        }
        if stale {
            caption(Self.lastGoodText(checkedAt ?? snapshot.fetchedAt, now: date))
        }
    }

    static func classicShowsPace(_ pace: Pace, limitWarning: String?) -> Bool {
        pace.needsAttention && limitWarning == nil
    }

    static func sourceCaption(_ snapshot: QuotaSnapshot) -> String? {
        if snapshot.source == "bridge" {
            return "via Claude Code's status line"
        }
        return LocalKeys.caption(forSource: snapshot.source)
    }

    @ViewBuilder
    private func expandedDetails(_ snapshot: QuotaSnapshot, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            UsageFactsGrid(
                facts: UsageFacts.facts(
                    for: snapshot.windows.first.map(RelayWindow.init),
                    pace: pace,
                    plan: snapshot.planLabel.flatMap { $0 == snapshot.primaryTitle ? nil : $0 },
                    checkedAt: checkedAt,
                    isStale: stale,
                    now: date
                ),
                columns: 2,
                labelFont: .system(size: 11),
                valueFont: .system(size: 13, weight: .medium),
                detailFont: .system(size: 11),
                spacing: 8,
                isStale: stale
            )
            if let primary = snapshot.windows.first, primary.isMetered, let week = weeks[primary.id], !week.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last 7 days")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Sparkline(history: week, level: stale || RelayWindow(primary).isAwaitingReading(at: date) ? nil : TokenroomTokens.usageColor(usedPercent: primary.usedPercent, isStale: false))
                        .frame(height: 36)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Usage over the last 7 days")
                .accessibilityValue(Self.weekSummary(week))
            }
            ForEach(extraWindows(snapshot)) { window in
                WindowRow(
                    title: window.displayTitle,
                    headline: windowHeadline(window),
                    usedPercent: window.isMetered ? window.usedPercent : nil,
                    isStale: stale || RelayWindow(window).isAwaitingReading(at: date),
                    paceMark: RelayWindow(window).isAwaitingReading(at: date) ? nil : windowPaces[window.id]?.elapsedFraction,
                    caption: windowDetail(window, stale: stale),
                    titleFont: .system(size: 12),
                    captionFont: .system(size: 11),
                    isAwaitingReading: RelayWindow(window).isAwaitingReading(at: date)
                )
            }
            if let banked = snapshot.availableBanked(at: date) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(banked.available == 1 ? "1 banked reset" : "\(banked.available) banked resets")
                        .font(.system(size: 12, weight: .medium))
                    Text("Use one in \(provider.toolName) to reset a limit early.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    ForEach(Array(banked.expiries.filter { $0 > date }.sorted().enumerated()), id: \.offset) { _, expiry in
                        Text("Expires \(expiry.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let extra = snapshot.extra, let text = Self.extraText(extra) {
                caption(text)
            }
            if Self.readsUnofficially(provider, snapshot: snapshot) {
                Divider().opacity(0.5)
                caption("Unofficial: read from the same endpoint \(provider.toolName) uses. It can change without notice.")
            }
        }
        .padding(.top, 2)
    }

    static func readsUnofficially(_ provider: Provider, snapshot: QuotaSnapshot) -> Bool {
        provider.isUnofficial && snapshot.source != "copilot-token"
    }

    static func weekSummary(_ week: UsageHistory) -> String {
        Sparkline.summary(week)
    }

    @ViewBuilder
    private func toggleable<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if let onToggleExpanded {
            Button(action: onToggleExpanded) {
                content()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Show less" : "Show details")
            .accessibilityHint(isExpanded ? "Shows less" : "Shows every window and the last 7 days")
        } else {
            content()
        }
    }

    private func header(percent: Double?, remaining: Double, stale: Bool) -> some View {
        header(value: percent.map { "\(QuotaStore.percentText($0))%" }, remaining: remaining, stale: stale)
    }

    static func amountHeadline(_ amount: QuotaAmount) -> String? {
        ReadingText.amountHeadline(amount)
    }

    private func headlineValue(_ snapshot: QuotaSnapshot) -> String? {
        guard let primary = snapshot.windows.first else { return nil }
        return ReadingText.headline(RelayWindow(primary), now: date)
    }

    private func header(value: String?, remaining: Double, stale: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ProviderMark(provider: provider, size: 28, showsSharedXPlan: showsSharedXPlan)
            Text(title)
                .font(.system(size: TokenroomTokens.popoverNameSize, weight: .semibold))
                .foregroundStyle(stale ? Color.secondary : Color.primary)
            Spacer(minLength: 8)
            HeadlineValue(value ?? "—", size: TokenroomTokens.popoverPercentSize, weight: .medium)
                .foregroundStyle(stale ? Color.secondary : TokenroomTokens.ink(remaining: remaining, isStale: false))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if onToggleExpanded != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
    }

    static func bankedText(_ banked: BankedResets, now: Date = .now) -> String {
        ReadingText.banked(banked, now: now)
    }

    static func extraText(_ extra: ExtraUsage) -> String? {
        ReadingText.extra(extra)
    }

    private func paceColor(_ pace: Pace) -> Color {
        guard pace.needsAttention else { return Color.secondary }
        switch pace.severity {
        case .critical: return TokenroomTokens.criticalText
        case .tight: return TokenroomTokens.accentText
        case .watch, .none: return Color.secondary
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TokenroomTokens.captionSize))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primaryCaption(_ snapshot: QuotaSnapshot) -> String {
        if snapshot.resetsAt.map({ $0 <= date }) == true { return "Reset · awaiting reading" }
        let reset: String?
        if snapshot.primaryTitle == "This cycle" {
            reset = RelativeTime.cycleDay(snapshot.resetsAt)
        } else {
            reset = RelativeTime.resets(snapshot.resetsAt, now: date)
        }
        if let reset {
            return "\(snapshot.primaryTitle) · \(reset)"
        }
        return snapshot.primaryTitle
    }

    private func extraWindows(_ snapshot: QuotaSnapshot) -> [QuotaWindow] {
        Array(snapshot.windows.dropFirst())
    }

    private func windowSummary(_ window: QuotaWindow) -> String {
        "\(window.displayTitle) \(RelayWindow(window).isAwaitingReading(at: date) ? "Reset · awaiting reading" : windowHeadline(window))"
    }

    private func windowHeadline(_ window: QuotaWindow) -> String {
        ReadingText.headline(RelayWindow(window), now: date)
    }

    private func windowDetail(_ window: QuotaWindow, stale: Bool) -> String? {
        if RelayWindow(window).isAwaitingReading(at: date) { return "Reset · awaiting reading" }
        var parts: [String] = []
        if let reset = RelativeTime.resets(window.resetsAt, now: date) {
            parts.append(reset)
        }
        if !stale, let pace = windowPaces[window.id] {
            parts.append(pace.caption())
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
