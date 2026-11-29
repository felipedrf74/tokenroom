import SwiftUI

/// One provider on the Usage tab: its long window (weekly, a month, a billing cycle) as a ring
/// with the even-pace notch, and its 5-hour session as a bar with the pace tick. Each says when
/// it resets, or when it runs out if that comes first.
struct UsageTileView: View {
    var reading: MobileStore.Reading
    var date: Date = .now
    /// Where the reading came from and its age, when the header above doesn't cover it.
    var showsOrigin = true
    var isLive = false
    /// Windows the Close to a limit card already speaks for: the tile says when they reset,
    /// rather than repeating the same warning a few lines down.
    var warnedWindows: Set<String> = []

    private var provider: RelayProvider { reading.provider }
    private var isStale: Bool { !provider.isLive }

    private func pace(_ window: RelayWindow) -> Pace? {
        UsageRanking.pace(for: window, isStale: isStale, history: reading.history[window.id], now: date)
    }

    var body: some View {
        let tile = UsageTiles.tile(for: provider)
        let isClose = [tile.ring, tile.bar].compactMap { $0 }.contains { !$0.isAwaitingReading(at: date) && UsageTiles.isClose($0, pace: pace($0)) }
        VStack(alignment: .leading, spacing: 10) {
            header
            if let ring = tile.ring {
                ringRow(ring)
            } else if let balance = tile.balance {
                balanceBlock(balance)
            }
            if let bar = tile.bar {
                barBlock(bar)
            } else if let detail = detail(tile) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let warning = UsageRanking.limitWarning(for: provider, now: date) {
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
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .opacity(isStale ? 0.7 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        // Being close already shows at the top of the tab, in the meter, and in the status line.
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

    /// Where the reading came from and how long ago, on one line at the foot of the tile:
    /// "From your Mac · 2m ago".
    private var origin: some View {
        let isSample = reading.source == SampleData.sourceLabel
        let symbol = isSample ? "sparkles" : reading.origin == .mac ? "laptopcomputer" : "iphone"
        let place = isSample ? "Sample data" : reading.origin.phrase
        let checked = checkedAt.map { " · \(RelativeTime.ago($0, now: date))" } ?? ""
        let aging = !isSample && tier == .aging
        let spacing = Provider(rawValue: provider.id)?.minimumInterval ?? 0
        let next = checkedAt.map { $0.addingTimeInterval(spacing) }
        let resting = isLive && reading.origin == .mac && spacing > 0 && (next.map { $0 > date } ?? false)
        let rest = resting ? next.map { " · next check in \(max(1, Int(($0.timeIntervalSince(date) / 60).rounded(.up))))m" } ?? "" : ""
        return Label {
            // Wraps rather than cutting the age short ("From your other iPhone · 12m ago" on an
            // SE, or at larger text): the age is what this line is for.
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
            ProviderMark(provider: provider, size: 22)
            Text(provider.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func ringRow(_ ring: RelayWindow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                // The stroke straddles the frame: this keeps it on the tile's text edge.
                UsageRing(used: ring.used, isStale: isStale || ring.isAwaitingReading(at: date), label: ReadingText.headline(ring, now: date), lineWidth: 5.5, paceMark: pace(ring)?.elapsedFraction,
                          isAwaitingReading: ring.isAwaitingReading(at: date))
                    .frame(width: 52, height: 52)
                    .padding(.leading, 2.75)
                Text(ring.displayTitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            WindowStatus(window: ring, pace: warnedWindows.contains(ring.id) ? nil : pace(ring), isStale: isStale, date: date)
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
            MeterTrack(usedPercent: bar.used, remaining: 100 - bar.used, isStale: isStale || bar.isAwaitingReading(at: date), paceMark: pace(bar)?.elapsedFraction, height: 5,
                       isAwaitingReading: bar.isAwaitingReading(at: date))
            WindowStatus(window: bar, pace: warnedWindows.contains(bar.id) ? nil : pace(bar), isStale: isStale, date: date)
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

    /// Under a ring with no bar: "249 of 300 requests", "$312.50 of $1,000", else the plan.
    private func detail(_ tile: UsageTile) -> String? {
        guard tile.balance == nil else { return nil }
        if let amount = tile.ring?.amount, let detail = ReadingText.amountDetail(amount) {
            return detail
        }
        return provider.plan
    }
}

/// When a window resets, or when it runs out if that comes first.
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

/// The top of the Usage tab: every window at 80% or more, or running ahead toward a run-out
/// before its reset, most urgent first. Follow starts the Live Activity for the first.
struct CloseToLimitCard: View {
    var windows: [CloseWindow]
    var date: Date = .now
    @Binding var showsAll: Bool
    var open: (String) -> Void
    /// The rows it shows. Tiles keep their own warning for any window past these.
    static let rowLimit = 4
    @State private var followError: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Close to a limit")
                    .foregroundStyle(.primary)
                Text("\(windows.count)")
                    .fontWeight(.regular)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 2)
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
                open(item.provider.id)
            } label: {
                HStack(spacing: 12) {
                    ProviderMark(provider: item.provider, size: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            // At the accessibility sizes the limit goes under the name, so neither is cut short.
                            let names = typeSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                            names {
                                Text(item.provider.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                                Text(window.displayTitle)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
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
        .padding(.vertical, 8)
    }

    /// "Runs out 10:18 AM · 35 min before it resets", "Limit reached · resets in 2h 10m",
    /// "Past 80% · resets Oct 1".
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
            let moment = Text("Runs out \(Pace.shortMoment(runsOut, now: date, timeZone: .current))")
                .fontWeight(.medium)
                .foregroundStyle(PaceStyle.color(pace.severity))
            return Text("\(moment) · \(UsageTiles.lead(runsOut: runsOut, resetsAt: pace.resetsAt))").foregroundStyle(.secondary)
        }
        let level = AlertPreferences.supportedThresholds.filter { Double($0) <= item.window.used }.max() ?? Int(UsageTiles.closeUse)
        let reset = ReadingText.reset(item.window, now: date).map { " · \($0)" } ?? ""
        return Text("Past \(level)%\(reset)").foregroundStyle(.secondary)
    }
}
