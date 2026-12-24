import SwiftUI

struct Sparkline: View {
    var history: UsageHistory
    var tint: Color = TokenroomTokens.chartLine
    var lineWidth: CGFloat = 1.5
    var level: Color? = nil

    var body: some View {
        Canvas { context, size in
            let values = history.used
            guard values.count > 1 else { return }
            let radius = lineWidth * 1.8
            let topInset = max(radius + 0.5, lineWidth)
            let bottomInset = max(lineWidth, 1.5)
            let plotHeight = max(1, size.height - topInset - bottomInset)
            let step = (size.width - (level == nil ? 0 : radius + 0.5)) / CGFloat(values.count - 1)
            let areaShading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [TokenroomTokens.chartAreaTop, TokenroomTokens.chartArea.opacity(0.0)]),
                startPoint: CGPoint(x: 0, y: topInset),
                endPoint: CGPoint(x: 0, y: size.height)
            )
            for segment in Self.segments(values) {
                let points = segment.map { index, value in
                    CGPoint(x: CGFloat(index) * step, y: topInset + plotHeight * (1 - CGFloat(value) / 100))
                }
                guard let first = points.first, let last = points.last else { continue }
                var line = Path()
                line.addLines(points)
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: areaShading)
                if points.count == 1 {
                    context.fill(Path(ellipseIn: CGRect(x: first.x - lineWidth, y: first.y - lineWidth, width: lineWidth * 2, height: lineWidth * 2)), with: .color(tint))
                } else {
                    context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
            if let level, let (index, value) = Self.segments(values).last?.last {
                let point = CGPoint(x: CGFloat(index) * step, y: min(max(topInset + plotHeight * (1 - CGFloat(value) / 100), radius), size.height - radius))
                context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)), with: .color(level))
            }
        }
        .accessibilityHidden(true)
    }

    static func summary(_ history: UsageHistory, unit: String = "") -> String {
        let used = history.points.map { $0.used }
        guard let latest = used.last, let highest = used.max() else { return "No readings" }
        return "Highest \(TokenroomFormat.percentText(highest))%\(unit), latest \(TokenroomFormat.percentText(latest))%\(unit)"
    }

    static func segments(_ values: [UInt8?]) -> [[(Int, Double)]] {
        var segments: [[(Int, Double)]] = []
        var current: [(Int, Double)] = []
        for (index, value) in values.enumerated() {
            if let value {
                current.append((index, Double(value)))
            } else if !current.isEmpty {
                segments.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }
}
