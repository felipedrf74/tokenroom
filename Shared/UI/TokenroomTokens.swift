import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

extension Color {
    init(light: (Double, Double, Double), dark: (Double, Double, Double)) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1)
        })
        #elseif os(iOS)
        self.init(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1)
        })
        #else
        self.init(red: dark.0 / 255, green: dark.1 / 255, blue: dark.2 / 255)
        #endif
    }
}

enum TokenroomTokens {
    static let tightRemaining = 25.0
    static let criticalRemaining = 10.0

    static let tight = Color(red: 196 / 255, green: 122 / 255, blue: 44 / 255)
    static let critical = Color(red: 194 / 255, green: 59 / 255, blue: 34 / 255)
    static let accentText = Color(light: (154, 85, 24), dark: (217, 143, 74))
    #if os(macOS)
    static let newsActionFill = Color(red: 177 / 255, green: 84 / 255, blue: 42 / 255)
    static let newsSecondaryText = Color(light: (100, 100, 100), dark: (170, 170, 170))
    #endif
    static let criticalText = Color(light: (194, 59, 34), dark: (255, 107, 79))
    static let usageHealthy = Color(red: 110 / 255, green: 196 / 255, blue: 245 / 255)
    static let usageWatch = Color(red: 242 / 255, green: 196 / 255, blue: 22 / 255)
    static let usageTight = Color(red: 232 / 255, green: 122 / 255, blue: 16 / 255)
    static let usageCritical = Color(red: 214 / 255, green: 45 / 255, blue: 38 / 255)
    static let fill = Color.primary.opacity(0.85)
    static let track = Color.primary.opacity(0.08)
    static let staleOpacity = 0.55

    static let menuLabelSize: CGFloat = 10
    static let menuPercentSize: CGFloat = 12
    static let menuIconSize: CGFloat = 16
    static let menuRowHeight: CGFloat = 20
    static let menuColumnSpacing: CGFloat = 3
    static let menuMeterFillWidth: CGFloat = 5
    static let menuMeterPairSpacing: CGFloat = 1
    static let menuMeterBarHeight: CGFloat = 18
    static let menuMeterSpacing: CGFloat = 2
    static let menuMeterStroke: CGFloat = 1
    static let menuMeterCorner: CGFloat = 2.5
    static let menuMeterFillInset: CGFloat = 2
    static let menuMeterFillCorner: CGFloat = 1
    static let menuMeterBarWidth = menuMeterFillWidth + 2 * menuMeterFillInset
    static let menuMeterGlyphGap: CGFloat = 2
    static let popoverNameSize: CGFloat = 13
    static let popoverPercentSize: CGFloat = 22
    static let captionSize: CGFloat = 11
    static let meterHeight: CGFloat = 8
    static let meterRadius: CGFloat = 6
    static let rhythm: CGFloat = 8
    static let cardPadding: CGFloat = 12
    static let cardGap: CGFloat = 8
    static let popoverWidth: CGFloat = 360

    static func ink(remaining: Double, isStale: Bool) -> Color {
        if isStale {
            return Color.secondary.opacity(staleOpacity)
        }
        if remaining <= criticalRemaining {
            return criticalText
        }
        return Color.primary
    }

    static func meterFill(remaining: Double, isStale: Bool) -> Color {
        ink(remaining: remaining, isStale: isStale)
    }

    static func usageColor(usedPercent: Double, isStale: Bool) -> Color {
        if isStale {
            return Color.secondary.opacity(0.72)
        }
        let used = max(0, min(100, usedPercent))
        if used >= 90 { return usageCritical }
        if used >= 75 { return usageTight }
        if used >= 50 { return usageWatch }
        return usageHealthy
    }

    static func usageTones(usedPercent: Double) -> (start: Color, end: Color) {
        let end = usageColor(usedPercent: usedPercent, isStale: false)
        return (end.mix(with: .white, by: 0.14), end)
    }

    static let control = Color(light: (0, 122, 255), dark: (10, 132, 255))

    static let newsAction = Color.primary

    static let chartLine = Color.secondary
    static let chartArea = Color.primary.opacity(0.06)
    static let chartAreaTop = Color.primary.opacity(0.085)
    static let paceMark = Color.primary.opacity(0.5)
    static let quietHairline = Color.primary.opacity(0.08)
    static let instrumentSurface = Color(red: 20 / 255, green: 21 / 255, blue: 23 / 255)
    static let instrumentWell = Color(red: 11 / 255, green: 12 / 255, blue: 14 / 255)
    static let strataBand = Color(light: (245, 245, 247), dark: (28, 28, 30))
    static let strataBandAlt = Color(light: (255, 255, 255), dark: (22, 22, 24))
}

extension PaceTone {
    func historyColor(for window: RelayWindow, history: UsageHistory) -> Color? {
        guard self != .unavailable, let last = history.points.last, abs(last.used - window.used) <= 5 else { return nil }
        if let reset = history.windowResetsAt, let next = window.resetsAt,
           abs(next.timeIntervalSince(reset)) > UsageHistory.resetJitter { return nil }
        return color()
    }

    func color(secondary: Bool = false) -> Color {
        switch self {
        case .unavailable:
            return Color.primary.opacity(0.48)
        case .onTrack, .secondaryTrack:
            return secondary || self == .secondaryTrack ? Color(light: (125, 102, 222), dark: (171, 148, 255)) : TokenroomTokens.usageHealthy
        case .early(let percent):
            if percent <= 15 { return TokenroomTokens.usageWatch }
            if percent >= 80 { return TokenroomTokens.usageCritical }
            if percent < 50 {
                return TokenroomTokens.usageWatch.mix(with: TokenroomTokens.usageTight, by: Double(percent - 15) / 35)
            }
            return TokenroomTokens.usageTight.mix(with: TokenroomTokens.usageCritical, by: Double(percent - 50) / 30)
        case .exhausted:
            return TokenroomTokens.usageCritical
        }
    }
}
