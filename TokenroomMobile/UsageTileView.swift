import SwiftUI

struct RefreshPresentation {
    let staleCause: String?
    let note: String?

    init(reading: MobileStore.Reading, note: String?, now: Date) {
        var causes: [String] = []
        if !reading.provider.isLive {
            if let message = reading.provider.message, !message.isEmpty, !message.hasPrefix(ReadingFreshness.staleMessagePrefix) {
                causes.append(message)
            }
            if reading.collectorIsSilent(at: now), let generated = reading.collectorSeenAt {
                let device = reading.origin == .mac ? "Mac" : "other iPhone"
                let age = RelativeTime.ago(generated, now: now)
                let confirmation = reading.silenceIsConfirmed ? " No newer update was found in iCloud." : ""
                causes.append("Your \(device) created this update \(age)." + confirmation)
            }
        }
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

struct UsageTileView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var reading: MobileStore.Reading
    var plan: UsageBoard.Plan
    var date: Date = .now
    var showsOrigin = true
    var isLive = false
    var refreshNote: String?

    private var provider: RelayProvider { reading.provider }
    private var isStale: Bool { !provider.isLive }

    var body: some View {
        let tile = plan.tile
        let pair = plan.pair
        let tracks = plan.tracks
        let isClose = plan.isClose || pair != nil
        let refresh = RefreshPresentation(reading: reading, note: refreshNote, now: date)
        VStack(alignment: .leading, spacing: 10) {
            header
            if let window = plan.limitingWindow,
               tracks?.contains(window) != true,
               window.id != pair?.full.id,
               pair?.fullSessions.contains(where: { $0.id == window.id }) != true,
               window.id != tile.ring?.id,
               window.id != tile.bar?.id,
               !window.isAwaitingReading(at: date) {
                Text(ReadingText.limitingSummary(window, now: date))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TokenroomTokens.accentText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let tracks, provider.sharedXConnections == nil {
                trackedUsage(tracks, pair: pair)
            } else {
                if let ring = tile.ring {
                    ringRow(ring)
                } else if let balance = tile.balance {
                    balanceBlock(balance)
                }
                if let bar = tile.bar {
                    barBlock(bar, paired: false, pace: plan.barPace)
                } else if provider.sharedXConnections == nil, let detail = detail(tile) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if provider.sharedXConnections != nil, let source = Provider(rawValue: provider.id) {
                    SharedXPlanCaption(source: source, showsMarks: false)
                }
            }
            if let pair {
                let extra = pair.additionalLimits.filter { $0.id != plan.limitingWindow?.id }
                ForEach((pair.fullSessions + extra).filter { $0.id != pair.full.id && $0.id != tile.bar?.id && $0.id != tile.ring?.id }) { session in
                    Text(ReadingText.limitingSummary(session, now: date))
                        .font(.caption.weight(.medium)).foregroundStyle(TokenroomTokens.criticalText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let warning = UsageRanking.limitWarning(for: provider, excluding: plan.limitingWindow?.id, tracks: tracks, now: date) {
                Text(warning).font(.caption.weight(.medium)).foregroundStyle(TokenroomTokens.criticalText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if provider.isLive, let pending = provider.quotaWindows.first(where: {
                $0.isMetered && $0.id != tile.ring?.id && $0.id != tile.bar?.id && $0.isAwaitingReading(at: date)
            }) {
                Text("\(pending.displayTitle) · \(ReadingText.windowCountdown(pending, now: date))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let staleCause = refresh.staleCause {
                Text(staleCause)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let note = refresh.note {
                Text(note)
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            if showsOrigin || isStale {
                origin(showsInterval: refresh.note == nil)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5)
        }
        .opacity(isStale ? 0.7 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(refresh.tileValue(freshness: freshnessValue, isClose: isClose, timingProbe: timingProbe))
        .accessibilityIdentifier("tokenroom.tile.\(provider.id)")
    }

    private var tier: ReadingFreshness.Tier { reading.tier(at: date) }

    private var checkedAt: Date? { provider.checkedAt ?? provider.fetchedAt }

    private var freshnessValue: String {
        let age = checkedAt.map { ", checked \(RelativeTime.ago($0, now: date))" } ?? ""
        switch tier {
        case .fresh: return "Current" + age
        case .aging: return "Aging" + age
        case .stale: return isStale ? "Stale" : "Stale" + age
        }
    }

    private var timingProbe: [String] {
        #if DEBUG
        checkedAt.map { [String(format: "at %.3f", $0.timeIntervalSince1970)] } ?? []
        #else
        []
        #endif
    }

    private func origin(showsInterval: Bool) -> some View {
        let isSample = reading.source == SampleData.sourceLabel
        let symbol = isSample ? "sparkles" : reading.origin == .mac ? "laptopcomputer" : "iphone"
        let place = isSample ? "Sample data" : reading.origin.phrase
        let checked = checkedAt.map { stamp in
            let age = RelativeTime.ago(stamp, now: date)
            if isStale, provider.message?.hasPrefix(ReadingFreshness.staleMessagePrefix) == true {
                return " · Last successful check \(age)"
            }
            return " · checked \(age)"
        } ?? ""
        let aging = !isSample && tier == .aging
        let spacing = Provider(rawValue: provider.id)?.minimumInterval ?? 0
        let next = checkedAt.map { $0.addingTimeInterval(spacing) }
        let resting = showsInterval && isLive && !isStale && reading.origin == .mac && spacing > 0 && (next.map { $0 > date } ?? false)
        let rest = resting ? next.map { " · next check after \(Pace.shortMoment($0, now: date, timeZone: .current))" } ?? "" : ""
        return Label {
            Text(place + checked + rest)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: aging ? "clock" : symbol)
                .imageScale(.small)
        }
        .labelStyle(.titleAndIcon)
        .accessibilityLabel(place + (isStale ? checked : "") + rest)
        .font(.caption2.weight(aging ? .semibold : .regular))
        .foregroundStyle(aging ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
    }

    private var header: some View {
        HStack(spacing: 8) {
            ProviderMark(provider: provider, size: 24)
            Text(provider.name)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if provider.sharedXConnections != nil && !typeSize.isAccessibilitySize {
                Spacer(minLength: 6)
                SharedXMarkCluster(size: 20, haloColor: Color(.secondarySystemGroupedBackground))
            }
        }
    }

    @ViewBuilder
    private func trackedUsage(_ tracks: QuotaTracks, pair: WeeklyPair?) -> some View {
        let outerPace = plan.outerPace
        let innerPace = plan.innerPace
        let style = QuotaStyle(provider: provider, tracks: tracks, outerPace: outerPace, innerPace: innerPace, date: date)
        let chart = QuotaRings(style: style, side: 56)
            .overlay {
                if let history = reading.history[tracks.outer.id], !history.isEmpty {
                    Sparkline(history: history, level: style.tone(for: tracks.outer).historyColor(for: tracks.outer, history: history)).frame(width: 23, height: 13).accessibilityHidden(true)
                }
            }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                chart
                QuotaLegend(style: style).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                chart
                QuotaLegend(style: style)
            }
        }
        if let pair {
            WeeklyQuotaLine(pair: pair, tracks: tracks)
        }
        let sharedReset = tracks.outer.resetsAt.flatMap { first in
            tracks.inner.resetsAt.map { abs(first.timeIntervalSince($0)) < 60 }
        } ?? false
        VStack(alignment: .leading, spacing: 3) {
            trackStatus(tracks.outer, tracks: tracks, pace: outerPace, named: !sharedReset, showsReset: true)
            trackStatus(tracks.inner, tracks: tracks, pace: innerPace, named: true, showsReset: !sharedReset)
        }
        if let ring = plan.tile.ring, !tracks.contains(ring) {
            barBlock(ring, paired: pair != nil, pace: plan.ringPace)
        }
        if let bar = plan.tile.bar, !tracks.contains(bar) {
            barBlock(bar, paired: pair != nil, pace: plan.barPace)
        }
    }

    @ViewBuilder
    private func trackStatus(_ window: RelayWindow, tracks: QuotaTracks, pace: Pace?, named: Bool, showsReset: Bool) -> some View {
        if let pace, !plan.warnedWindows.contains(window.id), window.used < 100,
           pace.prominentRunOut(at: date) != nil || pace.isProjected {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(tracks.title(for: window) + " ·").font(.caption).foregroundStyle(.secondary)
                WindowStatus(window: window, pace: pace, isStale: false, date: date)
            }
        }
        if showsReset, let reset = ReadingText.reset(window, now: date) {
            let name = tracks.title(for: window)
            let title = named ? name : (window.windowKind == .weekly ? "Weekly" : "")
            if named && ["gemini-weekly", "3p-weekly"].contains(window.id), let end = window.resetsAt {
                Label("\(name) weekly · \(UsageFacts.countdown(to: end, now: date))", systemImage: "arrow.clockwise")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(name) weekly · \(reset)")
            } else {
                Text(title.isEmpty ? reset : "\(title) · \(reset)")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func ringRow(_ ring: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if provider.sharedXConnections != nil {
                let amount = HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HeadlineValue(ReadingText.headline(ring, now: date), style: .largeTitle, signStyle: .title3)
                    Text(typeSize.isAccessibilitySize ? "this week" : "used this week")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("used this week")
                }
                let reset = WindowStatus(window: ring, pace: nil, isStale: isStale, date: date)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        amount.fixedSize()
                        Spacer(minLength: 4)
                        reset.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        amount
                        reset
                    }
                }
                MeterTrack(usedPercent: ring.used, remaining: 100 - ring.used,
                           isStale: isStale, paceMark: plan.ringPace?.elapsedFraction, height: 8,
                           isAwaitingReading: ring.isAwaitingReading(at: date), tint: provider.paceTone(for: ring, pace: plan.ringPace, now: date).color())
                if let pace = plan.ringPace, !plan.warnedWindows.contains(ring.id),
                   pace.prominentRunOut(at: date) != nil || pace.isProjected {
                    WindowStatus(window: ring, pace: pace, isStale: isStale, date: date)
                }
            } else {
                compactRing(ring)
                WindowStatus(window: ring, pace: plan.warnedWindows.contains(ring.id) ? nil : plan.ringPace, isStale: isStale, date: date)
            }
        }
    }

    private func compactRing(_ ring: RelayWindow) -> some View {
        HStack(spacing: 10) {
            UsageRing(used: ring.used, isStale: isStale || ring.isAwaitingReading(at: date), label: ReadingText.headline(ring, now: date),
                      lineWidth: 5.5, paceMark: plan.ringPace?.elapsedFraction, isAwaitingReading: ring.isAwaitingReading(at: date), tint: provider.paceTone(for: ring, pace: plan.ringPace, now: date).color())
                .frame(width: 57, height: 57)
                .padding(3)
            VStack(alignment: .leading, spacing: 5) {
                Text(ring.displayTitle).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let history = reading.history[ring.id], !history.isEmpty {
                    Sparkline(history: history, level: provider.paceTone(for: ring, pace: plan.ringPace, now: date).historyColor(for: ring, history: history))
                        .frame(maxWidth: 56).frame(height: 17)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func sessionDescription(_ bar: RelayWindow, paired: Bool) -> String {
        let amount = ReadingText.headline(bar, now: date)
        guard paired, !bar.isAwaitingReading(at: date), !provider.isIndividuallyStale(bar, now: date) else {
            return "\(bar.displayTitle) \(amount)"
        }
        return "\(bar.displayTitle) \(amount) used, \(WeeklyPair.remainingPercent(used: bar.used)) left"
    }

    private func barBlock(_ bar: RelayWindow, paired: Bool, pace: Pace?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let title = Text(bar.displayTitle).font(.caption).foregroundStyle(.secondary)
            let value = HeadlineValue(ReadingText.headline(bar, now: date), style: .subheadline, signStyle: .caption2)
                .foregroundStyle(TokenroomTokens.ink(remaining: 100 - bar.used, isStale: isStale))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    title.fixedSize()
                    Spacer(minLength: 4)
                    value.fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    title
                    value
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(sessionDescription(bar, paired: paired))
            MeterTrack(usedPercent: bar.used, remaining: 100 - bar.used, isStale: isStale || bar.isAwaitingReading(at: date), paceMark: pace?.elapsedFraction, height: 5,
                       isAwaitingReading: bar.isAwaitingReading(at: date), tint: provider.paceTone(for: bar, pace: pace, now: date).color())
            let sameReset = bar.resetsAt.map { reset in
                [plan.tile.ring, plan.tracks?.outer, plan.tracks?.inner].compactMap { $0 }.contains { window in
                    window.id != bar.id && window.resetsAt.map { abs(reset.timeIntervalSince($0)) < 60 } == true
                }
            } ?? false
            let pace = plan.warnedWindows.contains(bar.id) ? nil : pace
            if !sameReset || pace?.prominentRunOut(at: date) != nil || pace?.isProjected == true || pace?.verdict == .limitReached
                || (provider.sharedXConnections == nil && plan.tracks == nil && plan.ringPace?.prominentRunOut(at: date) != nil) || bar.isAwaitingReading(at: date) {
                WindowStatus(window: bar, pace: pace, isStale: isStale, date: date)
            }
        }
    }

    private func balanceBlock(_ balance: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ReadingText.headline(balance, now: date))
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if balance.isAwaitingReading(at: date) {
                Text("Reset · awaiting reading").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !isStale, let forecast = Forecast.text(for: balance, history: reading.history[balance.id], checkedAt: provider.effectiveCheckedAt(for: balance), now: date) {
                Text(forecast)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func detail(_ tile: UsageTile) -> String? {
        guard tile.balance == nil else { return nil }
        if let amount = tile.ring?.amount, let detail = ReadingText.amountDetail(amount) {
            return detail
        }
        return provider.plan
    }
}

struct WindowStatus: View {
    var window: RelayWindow
    var pace: Pace?
    var isStale: Bool
    var date: Date = .now

    var body: some View {
        if let pace, pace.isProjected {
            Text(pace.caption(now: date))
                .font(.caption.weight(.medium))
                .foregroundStyle(PaceStyle.color(pace.severity))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } else if !isStale, let pace, pace.verdict == .limitReached {
            Text(pace.caption(now: date))
                .font(.caption.weight(.medium))
                .foregroundStyle(PaceStyle.color(pace.severity))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } else if !isStale, let pace, let runsOut = pace.prominentRunOut(at: date) {
            Text("Runs out \(Pace.shortMoment(runsOut, now: date, timeZone: .current))")
                .font(.caption.weight(.medium))
                .foregroundStyle(PaceStyle.color(pace.severity))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } else if let reset = ReadingText.reset(window, now: date) {
            Text(reset)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CloseToLimitCard: View {
    var windows: [CloseWindow]
    var date: Date = .now
    @Binding var showsAll: Bool
    var open: (String) -> Void
    static let rowLimit = UsageTiles.closeRowLimit
    @State private var followError: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text("Close to a limit")
                    .foregroundStyle(.primary)
                Text("\(windows.count)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ForEach(Array(windows.prefix(showsAll ? windows.count : Self.rowLimit).enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Divider()
                        .padding(.leading, 52)
                }
                row(item, isFirst: index == 0)
            }
            if windows.count > Self.rowLimit, !showsAll {
                Divider()
                    .padding(.leading, 52)
                Button {
                    showsAll = true
                } label: {
                    Label("Show \(windows.count - Self.rowLimit) more", systemImage: "chevron.down")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 52)
                .padding(.trailing, 16)
                .padding(.vertical, 10)
            }
            if let followError {
                Text(followError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }
        }
        .padding(.bottom, 4)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func row(_ item: CloseWindow, isFirst: Bool) -> some View {
        let window = item.window
        let stale = !item.provider.isLive
        let pair = item.provider.weeklyPair(now: date)
        let followable = isFirst && LiveActivities.candidate(in: item.provider, preferring: window.id, now: date)?.id == window.id
        return HStack(spacing: 12) {
            Button {
                open(item.provider.usageRoute(for: window.id))
            } label: {
                HStack(spacing: 12) {
                    ProviderMark(provider: item.provider, size: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        let heading = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                        heading {
                            ViewThatFits(in: .horizontal) {
                                if !typeSize.isAccessibilitySize {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(item.provider.name)
                                            .font(.subheadline.weight(.semibold))
                                            .fixedSize(horizontal: true, vertical: false)
                                        Text(window.displayTitle)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.provider.name)
                                        .font(.subheadline.weight(.semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(window.displayTitle)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                            HeadlineValue(ReadingText.headline(window, now: date), style: .body, signStyle: .caption)
                                .foregroundStyle(TokenroomTokens.ink(remaining: 100 - window.used, isStale: stale))
                        }
                        MeterTrack(usedPercent: window.used, remaining: 100 - window.used, isStale: stale, paceMark: item.pace?.elapsedFraction, height: 5, tint: item.provider.paceTone(for: window, pace: item.pace, now: date).color())
                        caption(item)
                            .font(.caption)
                            .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                        if let pair, pair.full.id == window.id {
                            WeeklyQuotaLine(pair: pair)
                                .padding(.top, 3)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows every window and the last 7 days")
            if followable {
                FollowButton(provider: item.provider, forecast: { $0.id == window.id ? item.pace : nil }, preferring: window.id, isCompact: true) { followError = $0 }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func caption(_ item: CloseWindow) -> Text {
        guard item.provider.isLive else {
            let checked = Text(ReadingText.lastChecked(item.provider.checkedAt ?? item.provider.fetchedAt, now: date))
                .fontWeight(.medium)
                .foregroundStyle(.primary)
            return Text("\(checked) · \(liveCaption(item))").foregroundStyle(.secondary)
        }
        return liveCaption(item)
    }

    private func liveCaption(_ item: CloseWindow) -> Text {
        if let pace = item.pace, pace.isProjected {
            return Text(pace.caption(now: date))
                .fontWeight(.medium)
                .foregroundStyle(PaceStyle.color(pace.severity))
        }
        if let pace = item.pace, pace.verdict == .limitReached {
            return Text(pace.caption(now: date))
                .fontWeight(.medium)
                .foregroundStyle(PaceStyle.color(pace.severity))
        }
        if let pace = item.pace, let runsOut = pace.currentRunOut {
            let severity: Pace.Severity = pace.severity == .watch ? .tight : pace.severity
            let moment = Text("Runs out \(Pace.shortMoment(runsOut, now: date, timeZone: .current))")
                .fontWeight(.medium)
                .foregroundStyle(PaceStyle.color(severity))
            return Text("\(moment) · \(UsageTiles.lead(runsOut: runsOut, resetsAt: pace.resetsAt))").foregroundStyle(.secondary)
        }
        let level = AlertPreferences.supportedThresholds.filter { Double($0) <= item.window.used }.max() ?? Int(UsageTiles.closeUse)
        let reset = ReadingText.reset(item.window, now: date).map { " · \($0)" } ?? ""
        return Text("Past \(level)%\(reset)").foregroundStyle(.secondary)
    }
}
