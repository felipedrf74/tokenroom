import SwiftUI

struct LimitLine: View {
    var window: RelayWindow
    var now: Date
    var isDimmed: Bool
    var isBlocked = false
    var isLead = true
    var size: CGFloat = 12
    var text: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text ?? ReadingText.caption(window, now: now))
                .font(.system(size: size).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let left = PopoverInsights.remaining(window, now: now) {
                HStack(spacing: 3) {
                    if isBlocked { Image(systemName: "lock.fill").imageScale(.small).accessibilityLabel("Blocked") }
                    Text(left).monospacedDigit()
                }
                .font(.system(size: size, weight: isLead ? .semibold : .medium))
                .foregroundStyle(color)
                .fixedSize()
                .layoutPriority(1)
            }
        }
    }

    private var color: Color {
        if isDimmed { return .secondary }
        if window.used >= 90 { return TokenroomTokens.criticalText }
        return isLead ? .primary : .secondary
    }
}
