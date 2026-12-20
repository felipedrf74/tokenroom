import CoreGraphics
import Foundation

enum MeterLayout {
    static func usedFraction(_ usedPercent: Double) -> CGFloat {
        CGFloat(min(max(usedPercent / 100, 0), 1))
    }

    static func fillLength(usedPercent: Double, total: CGFloat) -> CGFloat {
        let fraction = usedFraction(usedPercent)
        return fraction <= 0 ? 0 : total * fraction
    }

    static func pixelFillLength(usedPercent: Double, total: CGFloat, scale: CGFloat) -> CGFloat {
        let fraction = usedFraction(usedPercent)
        guard fraction > 0, total > 0, scale > 0 else { return 0 }
        let pixels = (total * scale).rounded(.down)
        guard fraction < 1, pixels > 1 else { return pixels / scale }
        return min(pixels - 1, max(1, (fraction * pixels).rounded())) / scale
    }

    static func drawnFillEnd(usedPercent: Double, total: CGFloat, height: CGFloat) -> CGFloat {
        fillLength(usedPercent: usedPercent, total: total)
    }

    static func shownUsed(_ usedPercent: Double, isAwaitingReading: Bool) -> Double {
        isAwaitingReading ? 0 : usedPercent
    }

    static func shownPace(_ pace: Double?, isStale: Bool, isAwaitingReading: Bool) -> Double? {
        guard !isStale, !isAwaitingReading, let pace else { return nil }
        return min(max(pace, 0), 1)
    }
}
