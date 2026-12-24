import SwiftUI

struct RefreshPresentation {
    static let routineNotes: Set<String> = ["Checked · unchanged", "Usage updated", "Checked by Mac"]

    let staleCause: String?
    let silence: String?
    let note: String?

    var shownCause: String? { staleCause == silence ? nil : staleCause }

    var shownNote: String? { note.flatMap { Self.routineNotes.contains($0) ? nil : $0 } }

    init(reading: MobileStore.Reading, note: String?, now: Date) {
        var causes: [String] = []
        var silence: String?
        if !reading.provider.isLive {
            if let message = reading.provider.message, !message.isEmpty, !message.hasPrefix(ReadingFreshness.staleMessagePrefix) {
                causes.append(message)
            }
            if reading.collectorIsSilent(at: now), let generated = reading.collectorSeenAt {
                let device = reading.origin == .mac ? "Mac" : "other iPhone"
                let age = RelativeTime.ago(generated, now: now)
                let confirmation = reading.silenceIsConfirmed ? " No newer update was found in iCloud." : ""
                let text = "Your \(device) created this update \(age)." + confirmation
                silence = text
                causes.append(text)
            }
        }
        self.silence = silence
        staleCause = causes.isEmpty ? nil : causes.joined(separator: " ")
        self.note = note.flatMap { text in
            text.isEmpty || causes.contains(text) || reading.source == SampleData.sourceLabel ? nil : text
        }
    }

    static func distinctCheck(for window: RelayWindow, in provider: RelayProvider) -> Date? {
        let checked = provider.effectiveCheckedAt(for: window)
        return checked == (provider.checkedAt ?? provider.fetchedAt) ? nil : checked
    }

    func tileValue(freshness: String, isClose: Bool, timingProbe: [String]) -> String {
        var parts = [freshness]
        if isClose { parts.append("Close to a limit") }
        if let note { parts.append(note) }
        return (parts + timingProbe).joined(separator: ", ")
    }
}

struct PlanFreshness {
    var reading: MobileStore.Reading
    var date: Date

    private var provider: RelayProvider { reading.provider }

    var checkedAt: Date? { provider.checkedAt ?? provider.fetchedAt }
    var tier: ReadingFreshness.Tier { reading.tier(at: date) }

    var value: String {
        let age = checkedAt.map { ", checked \(RelativeTime.ago($0, now: date))" } ?? ""
        switch tier {
        case .fresh: return "Current" + age
        case .aging: return "Aging" + age
        case .stale: return provider.isLive ? "Stale" + age : "Stale"
        }
    }

    var probe: [String] {
        #if DEBUG
        checkedAt.map { [String(format: "at %.3f", $0.timeIntervalSince1970)] } ?? []
        #else
        []
        #endif
    }
}

struct PlanOrigin: View {
    var reading: MobileStore.Reading
    var date: Date
    var showsOrigin = true
    var isLive = false
    var silence: String?
    var namesDevice = false

    private var provider: RelayProvider { reading.provider }
    private var isStale: Bool { !provider.isLive }
    private var isSample: Bool { reading.source == SampleData.sourceLabel }
    private var place: String {
        if isSample { return "Sample data" }
        return namesDevice && reading.origin == .mac && reading.source != "Mac" ? "From \(reading.source)" : reading.origin.phrase
    }
    private var freshness: PlanFreshness { PlanFreshness(reading: reading, date: date) }

    private var checked: String? {
        if isStale { return ReadingText.lastKnown(freshness.checkedAt, now: date) }
        return freshness.checkedAt.map { "Checked \(RelativeTime.ago($0, now: date))" }
    }

    private var rest: String? {
        guard let spacing = Provider(rawValue: provider.id)?.minimumInterval, spacing > 0, isLive, !isStale, reading.origin == .mac,
              let next = freshness.checkedAt?.addingTimeInterval(spacing), next > date else { return nil }
        return "Next check after \(Pace.shortMoment(next, now: date, timeZone: .current))"
    }

    var text: String {
        Self.line(isStale && !showsOrigin ? [checked] : [place, checked, rest])
    }

    var spoken: String {
        [silence, Self.line([place, isStale ? checked : nil, rest])].compactMap { $0 }.joined(separator: " ")
    }

    private static func line(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.enumerated().map { $0 == 0 ? $1 : $1.prefix(1).lowercased() + $1.dropFirst() }.joined(separator: " · ")
    }

    var body: some View {
        let aging = !isSample && freshness.tier == .aging
        let symbol = isSample ? "sparkles" : reading.origin == .mac ? "laptopcomputer" : "iphone"
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: aging ? "clock" : symbol)
                .imageScale(.small)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .foregroundStyle(aging ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .fontWeight(aging ? .medium : .regular)
    }
}

struct PlanGlyph: View {
    var provider: RelayProvider
    var plan: UsageBoard.Plan
    var date: Date
    var side: CGFloat = 56

    var body: some View {
        ZStack {
            if let tracks = plan.summary.tracks {
                QuotaRings(style: PlanGlyph.style(provider, plan: plan, tracks: tracks, date: date), side: side)
            } else if let lead = plan.summary.lead {
                let width = side * 0.102
                UsageRing(used: lead.window.used, isStale: !lead.isCurrent, label: "", lineWidth: width,
                          paceMark: lead.pace?.elapsedFraction, isAwaitingReading: lead.isAwaiting,
                          tint: provider.paceTone(for: lead.window, pace: lead.pace, now: date).color())
                    .frame(width: side - width, height: side - width)
            }
            ProviderMark(provider: provider, size: plan.summary.lead == nil ? side * 0.72 : side * 0.38)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    static func style(_ provider: RelayProvider, plan: UsageBoard.Plan, tracks: QuotaTracks, date: Date) -> QuotaStyle {
        QuotaStyle(provider: provider, tracks: tracks, outerPace: plan.outerPace, innerPace: plan.innerPace, date: date)
    }
}

struct PlanAmount: View {
    var plan: UsageBoard.Plan
    var isLive: Bool
    var date: Date
    var style: Font.TextStyle = .title2
    @ScaledMetric(relativeTo: .title2) private var gap = 4

    var body: some View {
        if let lead = plan.summary.lead {
            if lead.isAwaiting {
                Text("—")
                    .font(.system(style, design: .rounded, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(lead.window.displayTitle)
            } else {
                let left = WeeklyPair.remainingPercent(used: lead.window.used)
                HStack(alignment: .firstTextBaseline, spacing: gap) {
                    HeadlineValue(left, style: style, signStyle: .callout)
                        .foregroundStyle(PlanLines.ink(lead))
                    Text("left")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(PlanLines.spoken(lead))
            }
        } else if let balance = plan.summary.balance {
            Text(ReadingText.headline(balance, now: date))
                .font(.system(style, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isLive ? .primary : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

struct PlanLines {
    var provider: RelayProvider
    var plan: UsageBoard.Plan
    var date: Date

    static func ink(_ limit: PlanLimit) -> Color {
        limit.isCurrent && limit.blockedBy == nil ? TokenroomTokens.ink(remaining: 100 - limit.window.used, isStale: false) : .secondary
    }

    static func moreLimits(_ count: Int) -> String {
        count == 1 ? "1 more limit" : "\(count) more limits"
    }

    static func spoken(_ limit: PlanLimit) -> String {
        "\(limit.window.displayTitle) \(spokenAmount(limit))"
    }

    static func spokenAmount(_ limit: PlanLimit) -> String {
        "\(WeeklyPair.remainingPercent(used: limit.window.used)) \(ReadingText.remainingLabel(isLive: limit.isCurrent)), \(ReadingText.usedPercentText(limit.window))% used"
    }

    func context(_ lead: PlanLimit) -> String? {
        if provider.sharedXConnections != nil { return XSubscription.members }
        return plan.summary.others.isEmpty ? lead.window.amount.flatMap(ReadingText.amountDetail) : nil
    }

    func lastKnown(_ limit: PlanLimit) -> String? {
        guard provider.isLive, !limit.isCurrent, !limit.isAwaiting else { return nil }
        return ReadingText.lastKnown(provider.effectiveCheckedAt(for: limit.window), now: date)
    }

    func dot(_ window: RelayWindow) -> Text? {
        guard let tracks = plan.summary.tracks, tracks.contains(window) else { return nil }
        let color = PlanGlyph.style(provider, plan: plan, tracks: tracks, date: date).tone(for: window).color()
        let symbol = tracks.outer.id == window.id ? "circle" : "circle.fill"
        return Text("\(Image(systemName: symbol)) ").fontWeight(.black).font(.system(size: scaled(7))).baselineOffset(scaled(1.5)).foregroundStyle(color)
    }

    private func scaled(_ value: CGFloat) -> CGFloat {
        UIFontMetrics(forTextStyle: .footnote).scaledValue(for: value)
    }

    func title(_ window: RelayWindow) -> Text {
        let name = Text(window.displayTitle)
        return dot(window).map { Text("\($0)\(name)") } ?? name
    }

    func warning(_ limit: PlanLimit, prominent: Bool, namesAmount: Bool = false) -> Text? {
        guard !limit.isAwaiting else { return nil }
        if let note = limit.blockNote {
            return Text("\(Image(systemName: "lock.fill")) \(note)").foregroundStyle(.primary)
        }
        if let pace = limit.pace, pace.isProjected {
            return Text(pace.caption(now: date)).foregroundStyle(limit.isCurrent ? PaceStyle.color(pace.concern) : .secondary)
        }
        if limit.isReached {
            return Text("Limit reached").foregroundStyle(TokenroomTokens.criticalText)
        }
        guard limit.isCurrent, let pace = limit.pace else { return nil }
        if let runsOut = prominent ? pace.currentRunOut : pace.prominentRunOut(at: date) {
            return Text("Runs out \(Pace.shortMoment(runsOut, now: date, timeZone: .current))").foregroundStyle(PaceStyle.color(pace.concern))
        }
        guard prominent else { return nil }
        return Text(namesAmount ? Self.closeVerdict(limit, pace) : Self.verdict(pace)).foregroundStyle(PaceStyle.color(pace.concern))
    }

    static func closeVerdict(_ limit: PlanLimit, _ pace: Pace) -> String {
        guard limit.isClose, pace.verdict != .limitReached else { return verdict(pace) }
        let words = pace.verdict == .plentyLeft ? "should last" : verdict(pace).lowercased()
        return "\(WeeklyPair.remainingPercent(used: limit.window.used)) left, \(words)"
    }

    static func verdict(_ pace: Pace) -> String {
        switch pace.verdict {
        case .ahead: "Ahead of pace"
        case .plentyLeft: "Plenty left"
        case .onPace: "On pace"
        case .limitReached: "Limit reached"
        }
    }

    func reset(_ limit: PlanLimit, exact: Bool) -> String? {
        if exact, !limit.isAwaiting, let end = limit.window.resetsAt, end > date {
            return "resets \(Pace.shortMoment(end, now: date, timeZone: .current))"
        }
        return ReadingText.reset(limit.window, now: date)
    }

    func status(_ limit: PlanLimit, prominent: Bool, namesAmount: Bool = false) -> Text? {
        let warning = warning(limit, prominent: prominent, namesAmount: namesAmount)?.fontWeight(.medium)
        let runsOut = limit.blockedBy == nil && limit.pace?.currentRunOut != nil && warning != nil && !limit.isReached
        let reset = reset(limit, exact: runsOut)
        switch (warning, reset) {
        case let (warning?, reset?): return Text("\(warning) · \(Text(reset))").foregroundStyle(.secondary)
        case let (warning?, nil): return warning
        case let (nil, reset?): return Text(reset.capitalizedFirst).foregroundStyle(.secondary)
        case (nil, nil): return nil
        }
    }

    func other(_ limit: PlanLimit) -> Text {
        let window = limit.window
        let name = title(window).foregroundStyle(.secondary)
        guard !limit.isAwaiting else {
            return Text("\(name) · \(Text("Reset · awaiting reading"))").foregroundStyle(.secondary)
        }
        let left = Text("\(WeeklyPair.remainingPercent(used: window.used)) left")
            .fontWeight(.medium)
            .foregroundStyle(limit.isClose ? Self.ink(limit) : limit.isCurrent && limit.blockedBy == nil ? .primary : .secondary)
        let blocked = limit.blockedBy == nil ? Text("") : Text(" · \(Image(systemName: "lock.fill")) blocked").foregroundStyle(.secondary)
        let line = Text("\(name) \(left)\(blocked)")
        guard limit.isClose, limit.blockedBy == nil, let status = status(limit, prominent: true) else { return line }
        return Text("\(line)\(Text(" · ").foregroundStyle(.secondary))\(status)")
    }

    func spokenOther(_ limit: PlanLimit) -> String {
        guard !limit.isAwaiting else { return "\(limit.window.displayTitle), Reset · awaiting reading" }
        var parts = [Self.spoken(limit)]
        if let note = limit.blockNote { return parts[0] + ", " + note.prefix(1).lowercased() + note.dropFirst() }
        if limit.isClose {
            if limit.isReached { parts.append("limit reached") }
            else if let runsOut = limit.pace?.currentRunOut { parts.append("runs out \(Pace.shortMoment(runsOut, now: date, timeZone: .current))") }
            if let reset = ReadingText.reset(limit.window, now: date) { parts.append(reset) }
        }
        return parts.joined(separator: ", ")
    }
}

struct PlanNotes: View {
    var reading: MobileStore.Reading
    var refresh: RefreshPresentation
    var lastKnown: String?
    var date: Date
    var showsOrigin: Bool
    var isLive: Bool

    var body: some View {
        let freshness = PlanFreshness(reading: reading, date: date)
        if let banked = reading.provider.availableBanked(at: date) {
            Text("\(Image(systemName: "arrow.counterclockwise")) \(banked.available == 1 ? "1 banked reset" : "\(banked.available) banked resets")")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let lastKnown {
            Text(lastKnown)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let cause = refresh.shownCause {
            Text(cause)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let note = refresh.shownNote {
            Text(note)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
        if reading.source != SampleData.sourceLabel, showsOrigin || freshness.tier != .fresh {
            PlanOrigin(reading: reading, date: date, showsOrigin: showsOrigin, isLive: isLive && refresh.note == nil,
                       silence: refresh.shownCause == nil ? refresh.silence : nil)
        }
    }
}

struct TileName: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var name: String

    static func lines(_ name: String) -> [[String]] {
        let words = name.split(separator: " ").map(String.init)
        guard words.count > 1 else { return [[name]] }
        let twoLines = [words.dropLast().joined(separator: " "), words[words.count - 1]]
        return words.count == 2 ? [[name], twoLines] : [[name], twoLines, words]
    }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                Text(name).fixedSize(horizontal: false, vertical: true)
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach(Self.lines(name), id: \.self) { lines in
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(lines.indices, id: \.self) { Text(lines[$0]).lineLimit(1).minimumScaleFactor(0.75) }
                        }
                    }
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
    }
}

struct UsageTileView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var reading: MobileStore.Reading
    var plan: UsageBoard.Plan
    var date: Date = .now
    var showsOrigin = false
    var isLive = false
    var refreshNote: String?

    private var provider: RelayProvider { reading.provider }
    private var isStale: Bool { !provider.isLive }

    var body: some View {
        let lines = PlanLines(provider: provider, plan: plan, date: date)
        let refresh = RefreshPresentation(reading: reading, note: refreshNote, now: date)
        let freshness = PlanFreshness(reading: reading, date: date)
        let isClose = provider.isLive && (plan.isClose || plan.pair != nil || plan.summary.lead?.isClose == true)
        VStack(alignment: .leading, spacing: 10) {
            let header = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            header {
                PlanGlyph(provider: provider, plan: plan, date: date, side: 52)
                VStack(alignment: .leading, spacing: 1) {
                    TileName(name: provider.name)
                    PlanAmount(plan: plan, isLive: !isStale, date: date)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                details(lines)
                PlanNotes(reading: reading, refresh: refresh, lastKnown: plan.summary.lead.flatMap(lines.lastKnown), date: date, showsOrigin: showsOrigin, isLive: isLive)
            }
            .font(.caption)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: UsageLayout.radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .contentShape(RoundedRectangle(cornerRadius: UsageLayout.radius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(refresh.tileValue(freshness: freshness.value, isClose: isClose, timingProbe: freshness.probe))
        .accessibilityHint(UsageLayout.hint)
        .accessibilityIdentifier("tokenroom.tile.\(provider.id)")
    }

    @ViewBuilder
    private func details(_ lines: PlanLines) -> some View {
        if let lead = plan.summary.lead {
            lines.title(lead.window)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            if let status = lines.status(lead, prominent: lead.isClose, namesAmount: true) {
                status.fixedSize(horizontal: false, vertical: true)
            }
            let others = plan.summary.others
            ForEach((others.filter(\.isClose) + others.filter { !$0.isClose }).prefix(2)) { limit in
                lines.other(limit)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(lines.spokenOther(limit))
            }
            if plan.summary.others.count > 2 {
                Text(PlanLines.moreLimits(plan.summary.others.count - 2))
                    .foregroundStyle(.secondary)
            }
            if let context = lines.context(lead) {
                Text(context)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if let balance = plan.summary.balance {
            if balance.isAwaitingReading(at: date) {
                Text("Reset · awaiting reading").foregroundStyle(.secondary)
            } else {
                Text(balance.displayTitle).foregroundStyle(.secondary)
                if !isStale, let forecast = Forecast.text(for: balance, history: reading.history[balance.id], checkedAt: provider.effectiveCheckedAt(for: balance), now: date) {
                    Text(forecast)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

enum UsageLayout {
    static let radius: CGFloat = 16
    static let margin: CGFloat = 16
    static let gap: CGFloat = 10
    static let hint = "Shows every limit and the last 7 days"
}

struct AttentionRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var reading: MobileStore.Reading
    var plan: UsageBoard.Plan
    var date: Date = .now
    var showsOrigin = false
    var isLive = false
    var refreshNote: String?

    private var provider: RelayProvider { reading.provider }

    var body: some View {
        let lines = PlanLines(provider: provider, plan: plan, date: date)
        let refresh = RefreshPresentation(reading: reading, note: refreshNote, now: date)
        let freshness = PlanFreshness(reading: reading, date: date)
        let isClose = provider.isLive && (plan.isClose || plan.pair != nil || plan.summary.lead?.isClose == true)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            PlanGlyph(provider: provider, plan: plan, date: date)
            VStack(alignment: .leading, spacing: 3) {
                heading(lines)
                VStack(alignment: .leading, spacing: 3) {
                    if let lead = plan.summary.lead, let status = lines.status(lead, prominent: true, namesAmount: true) {
                        status.fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(plan.summary.others) { limit in
                        lines.other(limit)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(lines.spokenOther(limit))
                    }
                    if let context = plan.summary.lead.flatMap(lines.context) {
                        Text(context)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    PlanNotes(reading: reading, refresh: refresh, lastKnown: plan.summary.lead.flatMap(lines.lastKnown), date: date, showsOrigin: showsOrigin, isLive: isLive)
                }
                .font(.footnote)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(refresh.tileValue(freshness: freshness.value, isClose: isClose, timingProbe: freshness.probe))
        .accessibilityHint(UsageLayout.hint)
        .accessibilityIdentifier("tokenroom.tile.\(provider.id)")
    }

    private func heading(_ lines: PlanLines) -> some View {
        let names = VStack(alignment: .leading, spacing: 1) {
            Text(provider.name)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if let lead = plan.summary.lead {
                lines.title(lead.window)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
        }
        let amount = PlanAmount(plan: plan, isLive: provider.isLive, date: date)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            names
            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
            amount.fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
        }
    }
}
