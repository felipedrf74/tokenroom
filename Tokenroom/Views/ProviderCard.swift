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
    var onRetry: () -> Void = {}
    var retryAt: Date?
    var date: Date = .now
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

    var reading: RelayProvider {
        RelayProvider(provider: provider, status: status, checkedAt: checkedAt)
    }

    var weeklyPair: WeeklyPair? { reading.weeklyPair(now: date) }

    func second(to lead: RelayWindow) -> RelayWindow? {
        guard !showsSharedXPlan else { return UsageTiles.mostUrgentFirst(closeWindows).first { $0.window.id != lead.id }?.window }
        if let pair = weeklyPair { return pair.other.id == lead.id ? nil : pair.other }
        if let limiting = limitingWindow, limiting.id != lead.id { return limiting }
        return reading.secondWindow(lead: lead, now: date)
    }

    func isBlocked(_ window: RelayWindow) -> Bool {
        weeklyPair.map { $0.hasBlockedBalance && $0.other.id == window.id } ?? false
    }

    func pairedDescription(_ pair: WeeklyPair, primary: RelayWindow) -> String {
        var windows = pair.reachedWindows + [pair.other]
        if !primary.isAwaitingReading(at: date), !windows.contains(where: { $0.id == primary.id }) { windows.insert(primary, at: 0) }
        let pending = reading.pendingQuotas(now: date).map { ReadingText.caption($0, now: date) }
        let summaries = windows.map { ReadingText.limitingSummary($0, now: date) }
        return ([title] + pending + summaries).joined(separator: ", ") + (pair.hasBlockedBalance ? ", balance locked" : "")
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
        UsageRanking.limitWarning(for: reading, now: date)
    }

    private var closeWindows: [CloseWindow] {
        UsageTiles.closeWindows(in: reading, paces: reading.windows.map { windowPaces[$0.id] }, now: date)
    }

    var limitingWindow: RelayWindow? {
        UsageTiles.limitingWindow(in: reading, close: closeWindows, sharedX: showsSharedXPlan, now: date)
    }

    private var secondaryLimitingSummary: String? {
        guard let window = limitingWindow,
              window.id != status.snapshot?.windows.first?.id
        else { return nil }
        return ReadingText.limitingSummary(window, now: date)
    }

    private var attention: String? {
        if let secondaryLimitingSummary { return secondaryLimitingSummary }
        return ReadingText.attention(reading, now: date, lead: reading.primaryWindow)
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let snapshot = status.snapshot {
                snapshotBlock(snapshot, stale: status.isStale)
                if case .expired = status {
                    HStack(alignment: .center, spacing: 10) {
                        caption(stateReason)
                        Spacer(minLength: 4)
                        stateActions.fixedSize()
                    }
                } else if case .rateLimited = status {
                    caption(stateReason)
                } else if case .unreadable = status {
                    caption(stateReason)
                }
            } else {
                stateBlock
            }
        }
        .padding(TokenroomTokens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface(cornerRadius: 10))
        .onHover { isHovered = onToggleExpanded != nil && $0 }
    }

    private var stateBlock: some View {
        HStack(spacing: 10) {
            ProviderMark(provider: provider, size: 28, showsSharedXPlan: showsSharedXPlan)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: TokenroomTokens.popoverNameSize, weight: .semibold))
                caption(stateReason)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            stateActions
        }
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
        let left = awaiting ? nil : primary.flatMap { PopoverInsights.remaining($0, now: date) }
        let reset = live ? primary.map { ReadingText.caption($0, now: date) } : nil
        let otherLimit = primary.flatMap { self.second(to: $0) }
        let second = otherLimit.map { ReadingText.limitingSummary($0, now: date) }
        let detail = attention == second ? nil : attention
        return [title, value, left, reset, detail, second, note, live ? pace?.caption(now: date) : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func compactRow(_ snapshot: QuotaSnapshot) -> some View {
        let stale = status.isStale
        let awaiting = snapshot.windows.first.map { RelayWindow($0).isAwaitingReading(at: date) } ?? false
        let dimmed = stale || awaiting
        let metered = snapshot.windows.first?.isMetered ?? true
        let note = Self.compactNote(status, provider: provider, checkedAt: checkedAt, now: date)
        return Button {
            onToggleExpanded?()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                ProviderMark(provider: provider, size: 20, showsSharedXPlan: showsSharedXPlan)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(stale ? Color.secondary : Color.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if let note {
                            Image(systemName: note.symbol)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .help(note.text)
                        }
                        if metered {
                            MeterTrack(
                                usedPercent: snapshot.usedPercent,
                                isStale: dimmed,
                                paceMark: awaiting ? nil : pace?.elapsedFraction,
                                height: 6,
                                isAwaitingReading: awaiting
                            )
                            .frame(width: 104)
                        }
                        HeadlineValue(headlineValue(snapshot) ?? "—", size: 13.5, weight: .semibold)
                            .foregroundStyle(dimmed ? Color.secondary : TokenroomTokens.ink(remaining: metered ? snapshot.remainingPercent : 100, isStale: false))
                            .lineLimit(1)
                            .frame(minWidth: 40, alignment: .trailing)
                    }
                    limitLines(snapshot, size: 11)
                    paceLine
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(cardSurface(cornerRadius: 8))
        .onHover { isHovered = $0 }
        .help("Show details")
        .accessibilityLabel(compactDescription(snapshot))
        .accessibilityHint("Shows every limit and the last 7 days")
    }

    @ViewBuilder
    private func limitLines(_ snapshot: QuotaSnapshot, size: CGFloat) -> some View {
        if let primary = snapshot.windows.first.map(RelayWindow.init) {
            let dimmed = status.isStale || primary.isAwaitingReading(at: date)
            LimitLine(window: primary, now: date, isDimmed: dimmed, isBlocked: isBlocked(primary), size: size, text: isExpanded ? primary.displayTitle : nil)
            if !isExpanded, let second = second(to: primary) {
                LimitLine(window: second, now: date, isDimmed: status.isStale, isBlocked: isBlocked(second), isLead: false, size: size)
            }
            if !isExpanded, !status.isStale, let pair = weeklyPair {
                reachedRows(pair, excluding: primary.id, size: size)
            }
        }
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

    static func showsSignInControls(for status: ProviderStatus) -> Bool {
        switch status {
        case .signedOut, .expired, .unreachable(nil):
            true
        default:
            false
        }
    }

    static func rateLimitedText(_ provider: Provider, until: Date) -> String {
        "Couldn't refresh. \(provider.displayName) asked to wait until \(until.formatted(date: .omitted, time: .shortened))."
    }

    static func lastGoodText(_ checkedAt: Date?, now: Date = .now) -> String {
        "Last good reading, \(RelativeTime.ago(checkedAt, now: now))."
    }

    var stateReason: String {
        if let hint = signInPhase.editorHint(for: provider, status: status) { return hint }
        if isWorking { return "Waiting for \(provider.installToolName)…" }
        if let install = installState { return "\(install.tool) isn't installed on this Mac." }
        guard let retryAt else { return statusReason }
        let time = Date(timeIntervalSinceReferenceDate: ceil(retryAt.timeIntervalSinceReferenceDate))
        return "\(statusReason) Retry online at \(time.formatted(date: .omitted, time: .standard))."
    }

    private var statusReason: String {
        if case .failed(let active, let message) = signInPhase, active == provider { return message }
        switch status {
        case .loading: return "Checking…"
        case .signedOut(let hint), .expired(let hint, _), .notEntitled(let hint): return hint
        case .rateLimited(let until, _): return Self.rateLimitedText(provider, until: until)
        case .unreachable: return "Couldn't reach \(provider.displayName)."
        case .unreadable: return Self.unreadableText(provider)
        case .live, .stale: return ""
        }
    }

    var retryTitle: String? {
        guard retryAt != nil else { return "Try Again" }
        return provider == .claude ? "Check Local" : nil
    }

    @ViewBuilder
    var stateActions: some View {
        if isWorking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Button("Cancel", action: onCancelSignIn)
                    .accessibilityLabel("Cancel signing in to \(title)")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else if let install = installState {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { installButtons(install.tool) }
                VStack(alignment: .trailing, spacing: 4) { installButtons(install.tool) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else {
            switch status {
            case .signedOut, .expired:
                Button(provider.signInTitle, action: onSignIn)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(signInPhase.editorHint(for: provider, status: status) ?? provider.signInHint)
                    .accessibilityLabel("\(provider.signInTitle), \(title)")
            case .unreachable(nil):
                if let retryTitle {
                    let label = retryAt == nil ? "Try \(title) again" : "Check Claude Code’s local status line"
                    Button(retryTitle, action: onRetry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(label)
                        .accessibilityLabel(label)
                }
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func installButtons(_ tool: String) -> some View {
        Button("Install \(tool)", action: onInstall)
        Button("Try Again", action: onSignIn)
            .accessibilityLabel("Try signing in to \(title) again")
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

    private func forecast(_ snapshot: QuotaSnapshot) -> String? {
        guard !status.isStale, let primary = snapshot.windows.first else { return nil }
        return Forecast.text(for: primary, history: weeks[primary.id], checkedAt: checkedAt ?? snapshot.fetchedAt, now: date)
    }

    @ViewBuilder
    private func snapshotBlock(_ snapshot: QuotaSnapshot, stale: Bool) -> some View {
        let awaiting = snapshot.windows.first.map { RelayWindow($0).isAwaitingReading(at: date) } ?? false
        if let primary = snapshot.windows.first, !primary.isMetered {
            toggleable {
                header(value: headlineValue(snapshot), remaining: 100, stale: stale || awaiting)
            }
            caption(awaiting ? "Reset · awaiting reading" : primary.displayTitle)
            if let forecast = forecast(snapshot) {
                caption(forecast)
            }
        } else {
            toggleable {
                VStack(alignment: .leading, spacing: 7) {
                    header(value: headlineValue(snapshot), remaining: snapshot.remainingPercent, stale: stale || awaiting)
                    MeterTrack(
                        usedPercent: snapshot.usedPercent,
                        isStale: stale || awaiting,
                        paceMark: awaiting ? nil : pace?.elapsedFraction,
                        isAwaitingReading: awaiting
                    )
                }
            }
            limitLines(snapshot, size: TokenroomTokens.captionSize)
            if let forecast = forecast(snapshot) {
                caption(forecast)
            }
        }
        if !isExpanded { paceLine }
        if isExpanded {
            expandedDetails(snapshot, stale: stale)
        }
        if let source = Self.sourceCaption(snapshot) {
            caption(source)
        }
        if stale {
            caption(Self.lastGoodText(checkedAt ?? snapshot.fetchedAt, now: date))
        }
    }

    @ViewBuilder
    private var paceLine: some View {
        if !status.isStale, let window = limitingWindow ?? reading.primaryWindow, !window.isAwaitingReading(at: date),
           let pace = windowPaces[window.id] ?? (window.id == reading.primaryWindowID ? pace : nil),
           !pace.isProjected, pace.verdict != .limitReached, Self.classicShowsPace(pace, limitWarning: limitWarning) {
            let text = pace.caption(now: date)
            Text(window.id == reading.primaryWindowID ? text : "\(window.displayTitle) \(text.prefix(1).lowercased())\(text.dropFirst())")
                .font(.system(size: TokenroomTokens.captionSize, weight: .medium))
                .foregroundStyle(PaceStyle.color(pace.concern))
                .fixedSize(horizontal: false, vertical: true)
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
            UsageBreakdown(provider: reading, date: date, estimatedWindowID: forecast(snapshot) == nil ? nil : snapshot.windows.first?.id)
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

    static func extraText(_ extra: ExtraUsage) -> String? {
        ReadingText.extra(extra)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TokenroomTokens.captionSize))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func extraWindows(_ snapshot: QuotaSnapshot) -> [QuotaWindow] {
        Array(snapshot.windows.dropFirst())
    }

    private func windowHeadline(_ window: QuotaWindow) -> String {
        ReadingText.headline(RelayWindow(window), now: date)
    }

    private func windowDetail(_ window: QuotaWindow, stale: Bool) -> String? {
        if RelayWindow(window).isAwaitingReading(at: date) { return "Reset · awaiting reading" }
        var parts: [String] = []
        if let left = PopoverInsights.remaining(RelayWindow(window), now: date) {
            parts.append(left)
        }
        if let reset = PopoverInsights.exactReset(RelayWindow(window), now: date) {
            parts.append(parts.isEmpty ? reset : reset.prefix(1).lowercased() + reset.dropFirst())
        }
        if !stale, let pace = windowPaces[window.id] {
            parts.append(pace.caption(now: date))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
