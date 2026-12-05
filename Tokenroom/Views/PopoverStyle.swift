import SwiftUI

enum PopoverStyle: String, CaseIterable, Identifiable {
    case orbit, instrument, strata, aurora, classic

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var width: CGFloat { self == .classic ? TokenroomTokens.popoverWidth : 420 }

    var summary: String {
        switch self {
        case .orbit: "Circular meters and a spacious provider detail."
        case .instrument: "Dark instruments with precise, segmented meters."
        case .strata: "Wide usage bands and prominent percentages."
        case .aurora: "A softly tinted surface with clear, flowing meters."
        case .classic: "The original Tokenroom cards and expandable details."
        }
    }
}

struct PopoverSurface: View {
    var style: PopoverStyle
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch style {
        case .classic:
            Color.clear
        case .instrument:
            TokenroomTokens.instrumentSurface
        case .aurora:
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: [
                        Color(red: 0.45, green: 0.64, blue: 0.88).opacity(scheme == .dark ? 0.075 : 0.085),
                        Color(red: 0.56, green: 0.72, blue: 0.86).opacity(scheme == .dark ? 0.025 : 0.03),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        case .orbit, .strata:
            Color(nsColor: .windowBackgroundColor)
        }
    }
}

struct PopoverValue: View {
    var text: String
    var size: CGFloat
    var monospaced = false

    var body: some View {
        let design: Font.Design = monospaced ? .monospaced : .default
        let weight: Font.Weight = text.hasSuffix("%") ? .medium : .semibold
        HeadlineValue(
            text: text,
            font: .system(size: size, weight: weight, design: design),
            signFont: .system(size: (size * 0.56).rounded(), weight: .regular, design: design)
        )
    }
}

struct PopoverMeter: View {
    var style: PopoverStyle
    var used: Double
    var isStale: Bool
    var paceMark: Double? = nil
    var height: CGFloat = 8
    var isAwaitingReading = false

    @Environment(\.colorScheme) private var scheme

    private var shownUsed: Double { MeterLayout.shownUsed(used, isAwaitingReading: isAwaitingReading) }
    private var shownPace: Double? { paceMark.flatMap { $0.isFinite ? MeterLayout.shownPace($0, isStale: isStale, isAwaitingReading: isAwaitingReading) : nil } }
    private var fraction: Double { min(max(shownUsed.isFinite ? shownUsed : 0, 0), 100) / 100 }
    private var tint: Color { TokenroomTokens.usageColor(usedPercent: shownUsed, isStale: isStale) }

    var body: some View {
        if style == .instrument {
            GeometryReader { geometry in
                let innerWidth = max(0, geometry.size.width - 3)
                let gap: CGFloat = 2
                let segmentWidth = max(0, (innerWidth - gap * 19) / 20)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(TokenroomTokens.instrumentWell)
                        .overlay {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
                        }
                    HStack(spacing: gap) {
                        ForEach(0..<20, id: \.self) { index in
                            RoundedRectangle(cornerRadius: 1.25, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(tint)
                                        .overlay {
                                            if let start = aheadStart, (Double(index) + 0.5) / 20 > start {
                                                Color.white.opacity(0.28)
                                            }
                                        }
                                        .frame(width: segmentWidth * CGFloat(min(max(fraction * 20 - Double(index), 0), 1)))
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 1.25, style: .continuous))
                        }
                    }
                    .padding(1.5)
                    instrumentPaceTick(innerWidth: innerWidth, segmentWidth: segmentWidth, gap: gap, xOffset: 1.5)
                }
            }
            .frame(height: height + 3)
            .accessibilityHidden(true)
        } else if style == .strata {
            let overhang: CGFloat = 1.5
            let corner: CGFloat = 3
            let fillOpacity: Double = isStale || scheme == .dark ? 1 : 0.88
            Canvas { context, size in
                let trackRect = CGRect(x: 0, y: overhang, width: size.width, height: height)
                let track = Path(roundedRect: trackRect, cornerRadius: corner, style: .continuous)
                context.fill(track, with: .color(TokenroomTokens.track))

                let fillWidth = size.width * fraction
                if fillWidth > 0 {
                    var bar = context
                    bar.clip(to: track)
                    let fillRect = CGRect(x: 0, y: overhang, width: fillWidth, height: height)
                    bar.fill(Path(fillRect), with: .color(tint.opacity(fillOpacity)))
                    if let start = aheadStart {
                        let startX = size.width * start
                        if fillWidth > startX {
                            bar.fill(Path(CGRect(x: startX, y: overhang, width: fillWidth - startX, height: height)),
                                     with: .color(.white.opacity(0.28)))
                        }
                    }
                }

                if let paceMark = shownPace {
                    let x = max(2, min(size.width - 2, (size.width * paceMark).rounded()))
                    var notch = context
                    notch.blendMode = .destinationOut
                    notch.fill(Path(CGRect(x: x - 1.5, y: overhang - 1, width: 3, height: height + 2)), with: .color(.black))
                    let marker = CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)
                    context.fill(Path(roundedRect: marker, cornerRadius: 0.75), with: .color(TokenroomTokens.paceMark))
                }
            }
            .frame(height: height + overhang * 2)
            .padding(.vertical, -overhang)
            .accessibilityHidden(true)
        } else {
            MeterTrack(usedPercent: used, remaining: 100 - used, isStale: isStale, paceMark: paceMark, height: height, isAwaitingReading: isAwaitingReading)
        }
    }

    private var aheadStart: Double? {
        guard let paceMark = shownPace, fraction > paceMark + 0.015 else { return nil }
        return paceMark
    }

    @ViewBuilder private func instrumentPaceTick(innerWidth: CGFloat, segmentWidth: CGFloat, gap: CGFloat, xOffset: CGFloat) -> some View {
        if let paceMark = shownPace {
            let gutterIndex = max(1, min(19, Int((paceMark * 20).rounded())))
            let gutterCenter = xOffset + CGFloat(gutterIndex) * segmentWidth + (CGFloat(gutterIndex) - 0.5) * gap
            let x = max(xOffset + 1, min(xOffset + innerWidth - 1, gutterCenter.rounded()))
            Capsule().fill(Color.white.opacity(0.84)).frame(width: 1.5, height: height + 4)
                .offset(x: x - 0.75)
        }
    }
}
