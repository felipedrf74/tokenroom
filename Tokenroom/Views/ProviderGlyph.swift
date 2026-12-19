import SwiftUI

struct ProviderGlyph: View {
    var provider: Provider
    var size: CGFloat = 11

    var body: some View {
        Group {
            if provider.assetName != nil {
                if provider == .claude {
                    ClaudeMark().padding(size / 32)
                } else if provider == .antigravity {
                    AntigravityMark().padding(size / 32)
                } else if provider == .cursor {
                    CursorMark().padding(size / 32)
                } else if let name = provider.menuGlyphName, let image = TokenroomImage.template(name) {
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .antialiased(true)
                        .scaledToFit()
                        .padding((size * provider.menuGlyphPadding).rounded())
                } else {
                    monogram
                }
            } else {
                monogram
            }
        }
        .frame(width: size, height: size, alignment: .center)
        .accessibilityHidden(true)
    }

    private var monogram: some View {
        Text(provider.monogram)
            .font(.system(size: size * (provider.monogram.count > 1 ? 0.46 : 0.62), weight: .bold, design: .rounded))
            .minimumScaleFactor(0.5)
            .lineLimit(1)
    }
}

private struct ClaudeMark: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let tips: [(Double, CGFloat, CGFloat)] = [
            (-111, 1, 0.105), (-80, 0.91, 0.08), (-51, 0.96, 0.115),
            (-9, 0.89, 0.08), (15, 0.99, 0.098), (46, 0.96, 0.09),
            (73, 0.83, 0.07), (98, 1, 0.105), (132, 0.96, 0.1),
            (153, 0.86, 0.075), (185, 0.98, 0.087), (213, 0.98, 0.12)
        ]
        var path = Path()
        for (degrees, length, width) in tips {
            let angle = degrees * .pi / 180
            let dx = CGFloat(cos(angle)), dy = CGFloat(sin(angle))
            func point(_ distance: CGFloat, _ side: CGFloat) -> CGPoint {
                CGPoint(x: center.x + radius * (distance * dx - side * dy),
                        y: center.y + radius * (distance * dy + side * dx))
            }
            path.move(to: point(0, -0.105))
            path.addLine(to: point(length - width, -width))
            path.addQuadCurve(to: point(length - width, width), control: point(length + width * 0.8, 0))
            path.addLine(to: point(0, 0.105))
            path.closeSubpath()
        }
        return path
    }
}

private struct AntigravityMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0.02, y: 0.88))
        path.addCurve(to: CGPoint(x: 0.5, y: 0.07), control1: CGPoint(x: 0.28, y: 0.63), control2: CGPoint(x: 0.24, y: 0.07))
        path.addCurve(to: CGPoint(x: 0.98, y: 0.88), control1: CGPoint(x: 0.76, y: 0.07), control2: CGPoint(x: 0.72, y: 0.63))
        path.addQuadCurve(to: CGPoint(x: 0.89, y: 0.91), control: CGPoint(x: 1.02, y: 0.98))
        path.addCurve(to: CGPoint(x: 0.5, y: 0.55), control1: CGPoint(x: 0.73, y: 0.83), control2: CGPoint(x: 0.7, y: 0.55))
        path.addCurve(to: CGPoint(x: 0.11, y: 0.91), control1: CGPoint(x: 0.3, y: 0.55), control2: CGPoint(x: 0.27, y: 0.83))
        path.addQuadCurve(to: CGPoint(x: 0.02, y: 0.88), control: CGPoint(x: -0.02, y: 0.98))
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width, y: rect.height))
    }
}

private struct CursorMark: View {
    var body: some View {
        Canvas { context, size in
            func face(_ points: [(CGFloat, CGFloat)], opacity: Double = 1) {
                var path = Path()
                path.addLines(points.map { CGPoint(x: $0.0 * size.width, y: $0.1 * size.height) })
                path.closeSubpath()
                var layer = context
                layer.opacity *= opacity
                layer.fill(path, with: .foreground)
            }
            face([(0.06, 0.25), (0.5, 0.02), (0.94, 0.25)], opacity: 0.68)
            face([(0.06, 0.25), (0.94, 0.25), (0.71, 0.63), (0.94, 0.75), (0.5, 0.98), (0.06, 0.75), (0.5, 0.5)])
            face([(0.06, 0.25), (0.5, 0.5), (0.06, 0.75)], opacity: 0.55)
            face([(0.94, 0.25), (0.94, 0.75), (0.71, 0.63)], opacity: 0.55)
        }
    }
}
