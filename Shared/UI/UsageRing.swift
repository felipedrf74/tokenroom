import SwiftUI

struct UsageRing: View {
    var used: Double
    var isStale: Bool
    var label: String
    var lineWidth: CGFloat? = nil
    var paceMark: Double? = nil
    var isAwaitingReading = false
    var labelColor: Color? = nil
    var labelDesign: Font.Design = .rounded
    var tint: Color? = nil
    var arcOpacity: Double = 1

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let width = lineWidth ?? max(3, side * 0.11)
            let pace = MeterLayout.shownPace(paceMark, isStale: isStale, isAwaitingReading: isAwaitingReading)
            let isThreeDigit = label.count >= 4
            let numberSize = side * (isThreeDigit ? 0.245 : 0.285)
            let signSize = side * (isThreeDigit ? 0.145 : 0.165)
            ZStack {
                Canvas { context, size in
                    draw(in: &context, size: size, radius: side / 2, width: width, pace: pace)
                }
                .frame(width: side + width * 2, height: side + width * 2)
                .opacity(arcOpacity)
                if !label.isEmpty {
                    HeadlineValue(
                        text: label,
                        font: .system(size: numberSize, weight: .semibold, design: labelDesign),
                        signFont: .system(size: signSize, weight: .medium, design: labelDesign)
                    )
                    .foregroundStyle(labelColor ?? .primary)
                    .minimumScaleFactor(0.55)
                    .lineLimit(1)
                    .frame(maxWidth: max(12, side - width * 2.25))
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, radius: CGFloat, width: CGFloat, pace: Double?) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let top = Angle.degrees(-90)
        var ring = context
        if let pace {
            let gap = max(3, width * 0.4)
            let notch = Path(CGRect(x: radius - width, y: -gap / 2, width: width * 2, height: gap))
                .applying(CGAffineTransform(rotationAngle: CGFloat(Angle.degrees(360 * pace).radians + top.radians)))
                .applying(CGAffineTransform(translationX: center.x, y: center.y))
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addPath(notch)
            ring.clip(to: outside, style: FillStyle(eoFill: true))
        }
        let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ring.stroke(circle, with: .color(TokenroomTokens.track), lineWidth: width)
        if fraction > 0 {
            let capFraction = min(0.06, width / (CGFloat.pi * max(1, radius * 2)))
            let drawnFraction: CGFloat = fraction >= 1 ? 1 : max(0.001, fraction * (1 - capFraction * 1.15))
            let arc = Path { path in
                path.addArc(center: center, radius: radius, startAngle: top,
                            endAngle: top + .degrees(Double(drawnFraction) * 360), clockwise: false)
            }
            ring.stroke(arc, with: fill(center: center, start: top), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        if let pace {
            let angle = CGFloat(Angle.degrees(360 * pace).radians + top.radians)
            var tick = Path()
            tick.move(to: CGPoint(x: center.x + (radius - width / 2) * cos(angle), y: center.y + (radius - width / 2) * sin(angle)))
            tick.addLine(to: CGPoint(x: center.x + (radius + width / 2) * cos(angle), y: center.y + (radius + width / 2) * sin(angle)))
            context.stroke(tick, with: .color(TokenroomTokens.paceMark), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }

    private var accessibilityValue: String {
        ReadingText.meterAccessibility(used: used, paceMark: paceMark, isStale: isStale, isAwaitingReading: isAwaitingReading)
    }

    private var fraction: CGFloat {
        MeterLayout.usedFraction(MeterLayout.shownUsed(used, isAwaitingReading: isAwaitingReading))
    }

    private func fill(center: CGPoint, start: Angle) -> GraphicsContext.Shading {
        if isStale {
            return .color(Color.secondary)
        }
        let end = tint ?? TokenroomTokens.usageColor(usedPercent: used, isStale: false)
        let tones = (start: end.mix(with: .white, by: 0.14), end: end)
        let lead = 10.0 / 360
        let tip = min(Double(fraction) + lead, 1 - lead / 2)
        let stops = [Gradient.Stop(color: tones.start, location: 0),
                     Gradient.Stop(color: tones.start, location: lead / 2),
                     Gradient.Stop(color: tones.end, location: tip),
                     Gradient.Stop(color: tones.end, location: tip + (1 - tip) / 2),
                     Gradient.Stop(color: tones.start, location: 1)]
        return .conicGradient(Gradient(stops: stops), center: center, angle: start - .degrees(10))
    }
}

struct QuotaStyle {
    let provider: RelayProvider
    let tracks: QuotaTracks
    let outerPace: Pace?
    let innerPace: Pace?
    let date: Date

    func tone(for window: RelayWindow) -> PaceTone {
        let pace = window.id == tracks.outer.id ? outerPace : innerPace
        let tone = PaceTone.reading(window: provider.timedQuota(window), pace: pace, now: date)
        return tone == .onTrack && window.id == tracks.inner.id ? .secondaryTrack : tone
    }
}

struct QuotaRings: View {
    let style: QuotaStyle
    let side: CGFloat

    var body: some View {
        let width = side * 0.102
        ZStack {
            ring(style.tracks.outer, diameter: side - width, width: width, pace: style.outerPace?.elapsedFraction)
            ring(style.tracks.inner, diameter: side * 0.61, width: width * 0.87, pace: style.innerPace?.elapsedFraction)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func ring(_ window: RelayWindow, diameter: CGFloat, width: CGFloat, pace: Double?) -> some View {
        UsageRing(used: window.used, isStale: false, label: "", lineWidth: width, paceMark: pace, tint: style.tone(for: window).color())
            .frame(width: diameter, height: diameter)
    }
}

struct QuotaLegend: View {
    let style: QuotaStyle
    private var tracks: QuotaTracks { style.tracks }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(tracks.outer)
            row(tracks.inner)
        }
        .font(.caption2)
    }

    private func row(_ window: RelayWindow) -> some View {
        let outer = window.id == tracks.outer.id
        let amount = ReadingText.usedPercentText(window) + "%"
        return HStack(spacing: 4) {
            Circle()
                .strokeBorder(style.tone(for: window).color(), lineWidth: outer ? 2 : 3)
                .frame(width: outer ? 8 : 6, height: outer ? 8 : 6)
                .frame(width: 8)
            Text(tracks.title(for: window))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(amount)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(TokenroomTokens.ink(remaining: 100 - window.used, isStale: false))
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(style.tone(for: window).warning)
        .accessibilityLabel(window.used >= 100 ? "\(window.displayTitle) 0% left" : "\(window.displayTitle) \(amount) used")
    }
}
