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

    static func compactText(for meters: [MenuMeter]) -> String {
        meters.map { "\($0.provider.shortName) \($0.displayValue)" }.joined(separator: "  ")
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

    var body: some View {
        Group {
            if meters.isEmpty {
                Text("Tokenroom")
                    .font(.system(size: TokenroomTokens.menuPercentSize, weight: .medium))
            } else {
                HStack(alignment: .center, spacing: columnSpacing) {
                    ForEach(MenuBarLayout.displayed(meters, style: style)) { meter in
                        column(meter)
                    }
                }
            }
        }
        .frame(height: TokenroomTokens.menuRowHeight)
        .padding(.horizontal, 2)
        .fixedSize()
        .transaction { $0.animation = nil }
    }

    private var columnSpacing: CGFloat {
        style == .meters ? TokenroomTokens.menuMeterSpacing : TokenroomTokens.menuColumnSpacing
    }

    @ViewBuilder
    private func column(_ meter: MenuMeter) -> some View {
        switch style {
        case .percents, .highest:
            percentColumn(meter)
        case .meters:
            meterColumn(meter)
        }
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
        let faded = meter.isStale ? TokenroomTokens.staleOpacity : 1
        return HStack(alignment: .center, spacing: 3) {
            glyph(for: meter)
                .opacity(0.92 * faded)
            Text(percent)
                .font(.system(size: TokenroomTokens.menuPercentSize, weight: .semibold).monospacedDigit())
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
        return HStack(alignment: .center, spacing: 3) {
            glyph(for: meter)
                .opacity(0.92 * faded)
            MenuUsageBar(
                usedPercent: meter.drawnUsedPercent,
                remaining: meter.remaining,
                isStale: meter.isStale,
                isIndeterminate: meter.isPlaceholder || meter.isAwaitingReading
            )
        }
        .foregroundStyle(.primary)
        .frame(height: TokenroomTokens.menuRowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meter.accessibilityText)
    }
}

struct MenuUsageBar: View {
    var usedPercent: Double
    var remaining: Double
    var isStale: Bool
    var isIndeterminate = false

    var body: some View {
        let fraction = MeterLayout.usedFraction(usedPercent)
        Canvas { context, size in
            let stroke = TokenroomTokens.menuMeterStroke
            let outline = CGRect(
                x: stroke / 2,
                y: stroke / 2,
                width: max(size.width - stroke, 1),
                height: max(size.height - stroke, 1)
            )
            let inner = outline.insetBy(dx: stroke / 2, dy: stroke / 2)
            let well = inner.insetBy(dx: TokenroomTokens.menuMeterFillInset, dy: TokenroomTokens.menuMeterFillInset)
            let radius = TokenroomTokens.menuMeterCorner
            let rim = Path(roundedRect: outline, cornerRadius: radius, style: .continuous)
            let fillRadius = max(radius - stroke / 2 - TokenroomTokens.menuMeterFillInset, 0.7)

            if isIndeterminate, well.width > 0, well.height > 0 {
                let dashHeight: CGFloat = 1.4
                let dashRect = CGRect(
                    x: well.minX,
                    y: well.midY - dashHeight / 2,
                    width: well.width,
                    height: dashHeight
                )
                context.fill(
                    Path(roundedRect: dashRect, cornerRadius: dashHeight / 2, style: .continuous),
                    with: .color(Color.primary.opacity(0.45))
                )
            } else if fraction > 0, well.width > 0, well.height > 0 {
                let fillHeight = MeterLayout.fillLength(usedPercent: usedPercent, total: well.height)
                let fillRect = CGRect(
                    x: well.minX,
                    y: well.maxY - fillHeight,
                    width: well.width,
                    height: fillHeight
                )
                let corner = min(fillRadius, fillRect.height / 2)
                context.fill(
                    Path(roundedRect: fillRect, cornerRadius: corner, style: .continuous),
                    with: .color(TokenroomTokens.usageColor(usedPercent: usedPercent, isStale: isStale))
                )
            }
            context.stroke(rim, with: .color(Color.primary.opacity(0.65)), lineWidth: stroke)
        }
        .frame(width: TokenroomTokens.menuMeterBarWidth, height: TokenroomTokens.menuMeterBarHeight)
        .accessibilityHidden(true)
    }
}
