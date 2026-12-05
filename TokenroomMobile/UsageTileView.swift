import SwiftUI

struct UsageTileView: View {
    var reading: MobileStore.Reading
    var plan: UsageBoard.Plan
    var date: Date = .now
    var showsOrigin = true
    var isLive = false

    private var provider: RelayProvider { reading.provider }
    private var isStale: Bool { !provider.isLive }

    var body: some View {
        let tile = plan.tile
        let isClose = plan.isClose
        VStack(alignment: .leading, spacing: 10) {
            header
            if let window = plan.limitingWindow,
               window.id != tile.ring?.id,
               window.id != tile.bar?.id,
               !window.isAwaitingReading(at: date) {
                Text(ReadingText.limitingSummary(window, now: date))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TokenroomTokens.accentText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let ring = tile.ring {
                ringRow(ring)
            } else if let balance = tile.balance {
                balanceBlock(balance)
            }
            if let bar = tile.bar {
                barBlock(bar)
            } else if provider.sharedXConnections == nil, let detail = detail(tile) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let warning = UsageRanking.limitWarning(for: provider, excluding: plan.limitingWindow?.id, now: date) {
                Text(warning).font(.caption.weight(.medium)).foregroundStyle(TokenroomTokens.criticalText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isStale {
                Text(staleCause)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if showsOrigin || isStale {
                origin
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
        .accessibilityValue(([freshnessValue] + (isClose ? ["Close to a limit"] : []) + timingProbe).joined(separator: ", "))
        .accessibilityIdentifier("tokenroom.tile.\(provider.id)")
    }

    private var tier: ReadingFreshness.Tier { reading.tier(at: date) }

    private var checkedAt: Date? { provider.checkedAt ?? provider.fetchedAt }

    private var staleCause: String {
        if reading.collectorIsSilent(at: date), let seen = reading.collectorSeenAt {
            let device = reading.origin == .mac ? "Mac" : "other iPhone"
            return reading.silenceIsConfirmed
                ? "Your \(device) hasn't sent anything since \(RelativeTime.ago(seen, now: date))."
                : "Last update from your \(device) reached this iPhone \(RelativeTime.ago(seen, now: date))."
        }
        return provider.message ?? "Last reading \(RelativeTime.ago(checkedAt, now: date))."
    }

    private var freshnessValue: String {
        let age = checkedAt.map { ", checked \(RelativeTime.ago($0, now: date))" } ?? ""
        switch tier {
        case .fresh: return "Current" + age
        case .aging: return "Aging" + age
        case .stale: return "Stale" + age
        }
    }

    private var timingProbe: [String] {
        #if DEBUG
        checkedAt.map { [String(format: "at %.3f", $0.timeIntervalSince1970)] } ?? []
        #else
        []
        #endif
    }

    private var origin: some View {
        let isSample = reading.source == SampleData.sourceLabel
        let symbol = isSample ? "sparkles" : reading.origin == .mac ? "laptopcomputer" : "iphone"
        let place = isSample ? "Sample data" : reading.origin.phrase
        let checked = checkedAt.map { stamp in
            let age = RelativeTime.ago(stamp, now: date)
            return " · checked \(age)"
        } ?? ""
        let aging = !isSample && tier == .aging
        let spacing = Provider(rawValue: provider.id)?.minimumInterval ?? 0
        let next = checkedAt.map { $0.addingTimeInterval(spacing) }
        let resting = isLive && reading.origin == .mac && spacing > 0 && (next.map { $0 > date } ?? false)
        let rest = resting ? next.map { " · next check in \(max(1, Int(($0.timeIntervalSince(date) / 60).rounded(.up))))m" } ?? "" : ""
        return Label {
            Text(place + checked + rest)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: aging ? "clock" : symbol)
                .imageScale(.small)
        }
        .labelStyle(.titleAndIcon)
        .font(.caption2.weight(aging ? .semibold : .regular))
        .foregroundStyle(aging ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
    }

    private var header: some View {
        HStack(spacing: 8) {
            ProviderMark(provider: provider, size: 24)
            Text(provider.name)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if provider.sharedXConnections != nil {
                Spacer(minLength: 6)
                SharedXMarkCluster(size: 20, haloColor: Color(.secondarySystemGroupedBackground))
            }
        }
    }

    private func ringRow(_ ring: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if provider.sharedXConnections != nil, let source = Provider(rawValue: provider.id) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HeadlineValue(ReadingText.headline(ring, now: date), style: .largeTitle, signStyle: .title3)
                    Text("used this week").font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    WindowStatus(window: ring, pace: plan.warnedWindows.contains(ring.id) ? nil : plan.ringPace, isStale: isStale, date: date)
                }
                MeterTrack(usedPercent: ring.used, remaining: 100 - ring.used,
                           isStale: isStale, paceMark: plan.ringPace?.elapsedFraction, height: 8,
                           isAwaitingReading: ring.isAwaitingReading(at: date))
                SharedXPlanCaption(source: source, showsMarks: false)
                    .padding(.top, 2)
            } else {
                compactRing(ring)
                WindowStatus(window: ring, pace: plan.warnedWindows.contains(ring.id) ? nil : plan.ringPace, isStale: isStale, date: date)
            }
        }
    }

    private func compactRing(_ ring: RelayWindow) -> some View {
        HStack(spacing: 10) {
            UsageRing(used: ring.used, isStale: isStale || ring.isAwaitingReading(at: date), label: ReadingText.headline(ring, now: date),
                      lineWidth: 5.5, paceMark: plan.ringPace?.elapsedFraction, isAwaitingReading: ring.isAwaitingReading(at: date))
                .frame(width: 57, height: 57)
                .padding(3)
            VStack(alignment: .leading, spacing: 5) {
                Text(ring.displayTitle).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let history = reading.history[ring.id], !history.isEmpty {
                    Sparkline(history: history)
                        .frame(maxWidth: 56).frame(height: 17)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func barBlock(_ bar: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(bar.displayTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                HeadlineValue(ReadingText.headline(bar, now: date), style: .subheadline, signStyle: .caption2)
                    .foregroundStyle(TokenroomTokens.ink(remaining: 100 - bar.used, isStale: isStale))
            }
            MeterTrack(usedPercent: bar.used, remaining: 100 - bar.used, isStale: isStale || bar.isAwaitingReading(at: date), paceMark: plan.barPace?.elapsedFraction, height: 5,
                       isAwaitingReading: bar.isAwaitingReading(at: date))
            WindowStatus(window: bar, pace: plan.warnedWindows.contains(bar.id) ? nil : plan.barPace, isStale: isStale, date: date)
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
            } else if !isStale, let forecast = Forecast.text(for: balance, history: reading.history[balance.id], checkedAt: provider.checkedAt ?? provider.fetchedAt, now: date) {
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
        } else if !isStale, let pace, let runsOut = pace.currentRunOut {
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
        let followable = isFirst && LiveActivities.candidate(in: item.provider, preferring: window.id, now: date)?.id == window.id
        return HStack(spacing: 12) {
            Button {
                open(item.provider.usageRoute(for: window.id))
            } label: {
                HStack(spacing: 12) {
                    ProviderMark(provider: item.provider, size: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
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
                                        .lineLimit(2)
                                    Text(window.displayTitle)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 4)
                            HeadlineValue(ReadingText.headline(window, now: date), style: .body, signStyle: .caption)
                                .foregroundStyle(TokenroomTokens.ink(remaining: 100 - window.used, isStale: stale))
                        }
                        MeterTrack(usedPercent: window.used, remaining: 100 - window.used, isStale: stale, paceMark: item.pace?.elapsedFraction, height: 5)
                        caption(item)
                            .font(.caption)
                            .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows every window and the last 7 days")
            if followable {
                FollowButton(provider: item.provider, preferring: window.id, isCompact: true) { followError = $0 }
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
