import SwiftUI

enum MenuBarDensity: Equatable {
    case comfortable
    case compact
}

enum MenuBarLayout {
    static func density(for meters: [MenuMeter]) -> MenuBarDensity {
        .compact
    }

    static func displayed(_ meters: [MenuMeter], style: MenuBarStyle) -> [MenuMeter] {
        guard style == .highest else { return meters }
        let readings = meters.filter { !$0.isPlaceholder && !$0.isAwaitingReading }
        let live = readings.filter { !$0.isStale }
        let pool = live.isEmpty ? readings : live
        guard let top = pool.max(by: { lhs, rhs in
            if lhs.urgency != rhs.urgency { return lhs.urgency < rhs.urgency }
            if (lhs.usedPercent >= 100) != (rhs.usedPercent >= 100) { return lhs.usedPercent < 100 }
            switch (lhs.runsOutAt, rhs.runsOutAt) {
            case let (left?, right?) where left != right: return left > right
            case (.some, nil): return false
            case (nil, .some): return true
            default: return lhs.usedPercent < rhs.usedPercent
            }
        }) ?? meters.first else { return [] }
        return [top]
    }

    static func preview(_ meters: [MenuMeter], style: MenuBarStyle) -> [MenuMeter] {
        let visible = displayed(meters, style: style)
        let sample = visible.prefix(4)
        if !sample.contains(where: { $0.weeklyPair != nil }),
           let pair = visible.dropFirst(sample.count).first(where: { $0.weeklyPair != nil }) {
            return Array(sample.dropLast()) + [pair]
        }
        if style == .meters, !sample.contains(where: { $0.tracks != nil }),
           let dual = visible.dropFirst(sample.count).first(where: { $0.tracks != nil }) {
            return Array(sample.dropLast()) + [dual]
        }
        return Array(sample)
    }

    static func quotaLabel(_ name: String) -> String {
        guard name.count > 7 else { return name }
        return name.prefix(5).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    static func compactText(for meters: [MenuMeter]) -> String {
        meters.map { meter in
            let name = meter.provider.shortName
            guard let pair = meter.weeklyPair else { return "\(name) \(meter.displayValue)" }
            return "\(name) \(pair.compactReachedName) 100% · \(pair.balanceName) \(pair.leftText)"
        }.joined(separator: "  ")
    }

    static func tooltip(for meters: [MenuMeter]) -> String {
        if meters.isEmpty {
            return "Tokenroom"
        }
        return meters.map(\.accessibilityText).joined(separator: "\n")
    }
}

struct MenuBarLabel: View {
    var meters: [MenuMeter]
    var style: MenuBarStyle = .percents
    @Environment(\.displayScale) private var scale

    var body: some View {
        let visible = MenuBarLayout.displayed(meters, style: style)
        Group {
            if meters.isEmpty {
                Text("Tokenroom")
                    .font(.system(size: TokenroomTokens.menuPercentSize, weight: .medium))
            } else {
                HStack(alignment: .center, spacing: columnSpacing) {
                    ForEach(visible) { meter in
                        if meter.id != visible.first?.id {
                            Capsule()
                                .fill(Color.primary.opacity(0.33))
                                .frame(width: 1 / scale, height: 12)
                                .frame(width: style == .meters ? 1 : nil, alignment: .leading)
                                .accessibilityHidden(true)
                        }
                        column(meter)
                    }
                }
            }
        }
        .frame(height: TokenroomTokens.menuRowHeight)
        .padding(.horizontal, horizontalPadding(for: visible))
        .fixedSize()
        .transaction { $0.animation = nil }
    }

    private func horizontalPadding(for visible: [MenuMeter]) -> CGFloat {
        if style == .meters { return visible.count == 1 ? 0 : 1 }
        return visible.count == 1 && visible.first?.weeklyPair != nil ? 1 : 2
    }

    private var columnSpacing: CGFloat {
        style == .meters ? TokenroomTokens.menuMeterSpacing : TokenroomTokens.menuColumnSpacing
    }

    @ViewBuilder
    private func column(_ meter: MenuMeter) -> some View {
        if style == .meters {
            meterColumn(meter)
        } else if let pair = meter.weeklyPair {
            pairedColumn(meter, pair: pair)
        } else {
            percentColumn(meter)
        }
    }

    private func pairedColumn(_ meter: MenuMeter, pair: WeeklyPair) -> some View {
        HStack(spacing: 2) {
            percentColumn(meter)
            if pair.full.windowKind == .session {
                Text(WeeklyPair.duration(pair.full))
                    .font(.system(size: 9, weight: .medium))
                    .opacity(0.8)
            } else if pair.reachedSession != nil {
                Image(systemName: "hourglass.bottomhalf.filled").font(.system(size: 8))
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) {
                    Text(MenuBarLayout.quotaLabel(pair.balanceTitle))
                        .lineLimit(1)
                        .fixedSize()
                    if pair.hasBlockedBalance {
                        Image(systemName: "lock.fill").font(.system(size: 8))
                    }
                }
                .font(.system(size: 9, weight: .medium))
                .frame(height: 9)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(pair.leftPercent)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .tracking(-0.3)
                        .fixedSize()
                    Text("left")
                        .font(.system(size: 9, weight: .medium))
                        .opacity(0.8)
                }
                .fixedSize()
                .frame(minWidth: 40, alignment: .leading)
                .frame(height: 11)
            }
        }
        .fixedSize()
        .foregroundStyle(.primary)
        .frame(height: TokenroomTokens.menuRowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meter.accessibilityText)
    }

    @ViewBuilder
    private func glyph(for meter: MenuMeter) -> some View {
        if meter.showsSharedXPlan {
            XSubscriptionMark(size: TokenroomTokens.menuIconSize)
        } else {
            ProviderGlyph(provider: meter.provider, size: TokenroomTokens.menuIconSize)
        }
    }

    private func percentColumn(_ meter: MenuMeter) -> some View {
        let percent = meter.displayValue
        let paired = meter.weeklyPair != nil
        let faded = meter.isStale ? TokenroomTokens.staleOpacity : 1
        return HStack(alignment: .center, spacing: paired ? 2 : 3) {
            glyph(for: meter)
                .opacity(0.92 * faded)
            Text(percent)
                .font(.system(size: paired ? 10 : TokenroomTokens.menuPercentSize, weight: .semibold).monospacedDigit())
                .tracking(-0.3)
                .offset(y: 0.5)
                .opacity(faded)
        }
        .foregroundStyle(.primary)
        .frame(height: TokenroomTokens.menuRowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meter.accessibilityText)
    }

    private func meterColumn(_ meter: MenuMeter) -> some View {
        let faded = meter.isStale ? TokenroomTokens.staleOpacity : 1
        return HStack(alignment: .center, spacing: 1) {
            glyph(for: meter)
                .opacity(0.92 * faded)
            if let tracks = meter.tracks {
                MenuQuotaBars(tracks: tracks, outerPace: meter.barPace, innerPace: meter.secondBarPace)
                    .frame(width: 2 * TokenroomTokens.menuMeterSlotWidth + TokenroomTokens.menuMeterPairSpacing)
            } else {
                MenuUsageBar(
                    usedPercent: meter.drawnUsedPercent,
                    color: meter.isStale ? Color.secondary.opacity(0.72) : meter.barPace.color(),
                    isIndeterminate: meter.isPlaceholder || meter.isAwaitingReading
                )
                .frame(width: TokenroomTokens.menuMeterSlotWidth, alignment: .leading)
            }
            if let pair = meter.weeklyPair, pair.hasBlockedBalance || !pair.fullSessions.isEmpty {
                Image(systemName: pair.hasBlockedBalance ? "lock.fill" : "hourglass.bottomhalf.filled")
                    .font(.system(size: 7, weight: .semibold))
                    .opacity(0.8)
            }
        }
        .foregroundStyle(.primary)
        .frame(height: TokenroomTokens.menuRowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meter.accessibilityText)
        .accessibilityValue(meter.tracks == nil ? meter.barPace.warning : "")
    }
}

struct MenuQuotaBars: View {
    let tracks: QuotaTracks
    let outerPace: PaceTone
    let innerPace: PaceTone

    var body: some View {
        HStack(spacing: TokenroomTokens.menuMeterPairSpacing) {
            MenuUsageBar(usedPercent: tracks.outer.used, color: outerPace.color())
            MenuUsageBar(usedPercent: tracks.inner.used, color: innerPace.color(secondary: true))
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct MenuUsageBar: View {
    let usedPercent: Double
    let color: Color
    var isIndeterminate = false

    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pixel = 1 / scale
        let stroke = max(pixel, TokenroomTokens.menuMeterStroke)
        let inset = max(stroke, floor(TokenroomTokens.menuMeterFillInset * scale) / scale)
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let radius = TokenroomTokens.menuMeterCorner
            let outline = bounds.insetBy(dx: stroke / 2, dy: stroke / 2)
            let rim = Path(roundedRect: outline, cornerRadius: radius - stroke / 2, style: .continuous)
            context.fill(rim, with: .color(Color.primary.opacity(0.06)))
            context.stroke(rim, with: .color(Color.primary.opacity(scheme == .dark ? 0.95 : 0.62)), lineWidth: stroke)

            let well = bounds.insetBy(dx: inset, dy: inset)
            if isIndeterminate {
                let dash = CGRect(x: well.minX, y: well.midY - 1, width: well.width, height: 2)
                context.fill(Path(roundedRect: dash, cornerRadius: 1), with: .color(Color.primary.opacity(0.5)))
            } else if usedPercent > 0 {
                let length = MeterLayout.fillLength(usedPercent: usedPercent, total: well.height)
                let rounded = (length * scale).rounded() / scale
                let height = usedPercent >= 100 ? well.height : min(well.height - pixel, max(1, rounded))
                let fill = CGRect(x: well.minX, y: well.maxY - height, width: well.width, height: height)
                let corner = min(radius - inset, height / 2)
                context.fill(Path(roundedRect: fill, cornerRadius: corner, style: .continuous), with: .color(color))
            }
        }
        .frame(width: TokenroomTokens.menuMeterFillWidth + 2 * inset, height: TokenroomTokens.menuMeterBarHeight)
        .accessibilityHidden(true)
    }
}
