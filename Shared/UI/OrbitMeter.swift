import SwiftUI

struct OrbitControls: View {
    @Binding var showRemaining: Bool
    @Binding var showResets: Bool

    var body: some View {
        HStack(spacing: 8) {
            #if os(watchOS)
            Button(showRemaining ? "Left" : "Used") { showRemaining.toggle() }
                .accessibilityHint("Switch between used and remaining")
            #else
            Picker("Quota", selection: $showRemaining) {
                Text("Used").tag(false)
                Text("Left").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 180)
            Spacer(minLength: 0)
            #endif
            Button { showResets.toggle() } label: {
                Label("Resets", systemImage: showResets ? "calendar.badge.checkmark" : "calendar")
                    #if os(watchOS)
                    .labelStyle(.iconOnly)
                    #else
                    .font(.subheadline.weight(.medium))
                    #endif
                    .frame(minWidth: 32, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Reset times")
            .accessibilityValue(showResets ? "On" : "Off")
            .accessibilityAddTraits(showResets ? .isSelected : [])
        }
    }
}

struct OrbitMeter: View {
    let provider: RelayProvider
    let plan: UsageBoard.Plan
    let now: Date
    let showRemaining: Bool
    let showResets: Bool
    let side: CGFloat
    let horizontal: Bool

    var body: some View {
        let limits = OrbitLimits(provider: provider, plan: plan, now: now).limits
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            ZStack {
                ForEach(Array(limits.prefix(2).enumerated()), id: \.element.id) { index, limit in
                    ring(limit, index: index, paired: limits.count > 1)
                }
                ProviderMark(providerID: provider.id, monogram: provider.monogram, tint: provider.tint,
                             size: side * (limits.count > 1 ? 0.39 : 0.48), showsSharedXPlan: provider.sharedXConnections != nil)
            }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(provider.name)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(horizontal ? .leading : .center)
                    .frame(maxWidth: .infinity, alignment: horizontal ? .leading : .center)
                if provider.sharedXConnections != nil {
                    Text(XSubscription.members).foregroundStyle(.secondary)
                }
                ForEach(Array(limits.enumerated()), id: \.element.id) { index, limit in
                    if index == 2 { Divider().padding(.vertical, 2) }
                    line(limit, index: index, count: limits.count)
                }
            }
            .font(.caption)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func tint(_ limit: PlanLimit, index: Int) -> Color {
        guard limit.isCurrent, limit.blockedBy == nil else { return .secondary }
        let tone = PaceTone.reading(window: provider.timedQuota(limit.window), pace: limit.pace, now: now)
        return tone.color(secondary: index == 1)
    }

    private func fraction(_ limit: PlanLimit) -> CGFloat {
        guard limit.isCurrent else { return 0 }
        let used = min(1, max(0, limit.window.used / 100))
        return CGFloat(showRemaining ? 1 - used : used)
    }

    private func ring(_ limit: PlanLimit, index: Int, paired: Bool) -> some View {
        let diameter = side * (paired ? (index == 0 ? 0.9 : 0.664) : 0.888)
        let width = side * (paired ? (index == 0 ? 0.08 : 0.072) : 0.09)
        let fill = fraction(limit)
        let cap = min(width / (2 * .pi * diameter), fill * 0.49)
        let color = tint(limit, index: index)
        return ZStack {
            Circle().stroke(Color.secondary.opacity(limit.isCurrent ? 0.16 : 0.4),
                            style: StrokeStyle(lineWidth: width, dash: limit.isCurrent ? [] : [width, width * 0.6]))
            if fill > 0 {
                Circle().trim(from: fill == 1 ? 0 : cap, to: fill == 1 ? 1 : fill - cap)
                    .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if fill > 0.08, fill < 1 {
                    Circle().fill(.white.opacity(0.8))
                        .frame(width: width * 0.42, height: width * 0.42)
                        .offset(y: -diameter / 2)
                        .rotationEffect(.degrees(Double(fill - cap) * 360))
                }
            }
        }
        .frame(width: diameter, height: diameter)
    }

    private func line(_ limit: PlanLimit, index: Int, count: Int) -> some View {
        let color = tint(limit, index: index)
        let window = limit.window
        let value = OrbitLimits.value(limit, remaining: showRemaining)
        let ink = TokenroomTokens.ink(remaining: 100 - window.used, isStale: !limit.isCurrent || limit.blockedBy != nil)
        return VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    key(window, index: index, color: color)
                    Spacer(minLength: 0)
                    Text(value).fontWeight(.semibold).foregroundStyle(ink)
                }
                VStack(alignment: .leading, spacing: 1) {
                    key(window, index: index, color: color)
                    Text(value).fontWeight(.semibold).foregroundStyle(ink)
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(limit.isAwaiting ? window.displayTitle : "\(window.displayTitle), \(value) \(showRemaining ? "left" : "used")")
            if index >= 2 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.secondary.opacity(0.16))
                        Capsule().fill(color).frame(width: proxy.size.width * fraction(limit))
                    }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            if limit.isAwaiting {
                Text("Reset · awaiting reading").foregroundStyle(.secondary)
            } else if !limit.isCurrent {
                Text(lastReading(window)).foregroundStyle(.secondary)
            } else {
                if let blocked = limit.blockNote {
                    Text(blocked).fontWeight(.medium)
                } else if limit.isReached {
                    Text("Limit reached").fontWeight(.medium)
                }
                if showResets || count == 1 || limit.isReached, let reset = window.resetsAt, reset > now {
                    Text("Resets \(Pace.shortMoment(reset, now: now, timeZone: .current))").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func key(_ window: RelayWindow, index: Int, color: Color) -> some View {
        HStack(spacing: 3) {
            if index < 2 {
                Image(systemName: index == 0 ? "circle" : "circle.fill")
                    .font(.system(size: 8, weight: .heavy)).foregroundStyle(color)
            }
            Text(OrbitLimits.title(window)).foregroundStyle(.secondary)
        }
    }

    private func lastReading(_ window: RelayWindow) -> String {
        guard let checked = provider.effectiveCheckedAt(for: window), !ReadingFreshness.isFuture(checked, now: now) else { return "Last known" }
        return "Last read \(checked.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
    }
}

struct OrbitNotice: View {
    let provider: RelayProvider
    let plan: UsageBoard.Plan
    let now: Date

    var body: some View {
        ForEach([plan.summary.lead].compactMap { $0 } + plan.summary.others) { limit in
            if let warning = OrbitLimits.runOut(limit, now: now) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(provider.name) · \(limit.window.displayTitle)").fontWeight(.semibold)
                    Text(warning).foregroundStyle(.secondary)
                }
                .font(.caption)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
