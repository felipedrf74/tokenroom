import SwiftUI

struct WeeklyQuotaLine: View {
    let window: RelayWindow
    let title: String
    let secondary: Bool
    var blockNote = ""

    init(window: RelayWindow, title: String, secondary: Bool) {
        self.window = window
        self.title = title
        self.secondary = secondary
    }

    init(pair: WeeklyPair, exhausted: Bool = false, tracks: QuotaTracks? = nil) {
        self.init(window: exhausted ? pair.full : pair.other,
                  title: exhausted ? pair.exhaustedTitle : tracks?.title(for: pair.other) ?? pair.balanceTitle,
                  secondary: exhausted)
        blockNote = exhausted ? "" : pair.blockNote
    }

    var body: some View {
        let name = !blockNote.isEmpty ? Text("\(title) \(Image(systemName: "lock.fill"))") : Text(title)
        let left = "\(WeeklyPair.remainingPercent(used: window.used)) left"
        let amount = Text(left)
            .monospacedDigit()
            .foregroundStyle(TokenroomTokens.ink(remaining: 100 - window.used, isStale: false))
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                name.fixedSize()
                Spacer(minLength: 0)
                amount.fixedSize()
            }
            VStack(alignment: .leading, spacing: 1) {
                name
                amount
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(secondary ? .caption : .system(.subheadline, design: .rounded, weight: .semibold))
        .foregroundStyle(secondary ? Color.secondary : Color.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.displayTitle) \(left)" + blockNote)
    }
}

struct WeeklyBalanceRing: View {
    let pair: WeeklyPair
    let tint: Color
    let side: CGFloat
    var showsValue = true

    var body: some View {
        let width = max(1.7, side * 0.1)
        ZStack {
            Circle().strokeBorder(.primary.opacity(0.14), lineWidth: width)
            Circle()
                .inset(by: width / 2)
                .trim(from: 0, to: pair.remainingFraction)
                .stroke(tint, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if showsValue {
                VStack(spacing: -1) {
                    Text(pair.leftPercent)
                        .font(.system(size: side * 0.29, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .foregroundStyle(TokenroomTokens.ink(remaining: 100 - pair.other.used, isStale: false))
                        .frame(width: side * 0.72)
                    Text("left")
                        .font(.system(size: side * 0.22, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

#if os(iOS) || os(watchOS)
struct WeeklyBalanceDial: View {
    let pair: WeeklyPair
    let monogram: String
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                WeeklyBalanceRing(pair: pair, tint: tint, side: side, showsValue: false)
                    .widgetAccentable()
                VStack(spacing: 0) {
                    HStack(spacing: side * 0.025) {
                        Text(monogram)
                        if pair.reachedSession != nil {
                            Image(systemName: "hourglass.bottomhalf.filled")
                        }
                    }
                    .font(.system(size: side * 0.135, weight: .medium))
                    .frame(width: side * 0.54)
                    HStack(spacing: side * 0.025) {
                        Text(pair.balanceTitle)
                        if pair.hasBlockedBalance {
                            Image(systemName: "lock.fill")
                        }
                    }
                    .font(.system(size: side * 0.155, weight: .medium))
                    .frame(width: side * 0.68)
                    Text(pair.leftText)
                        .font(.system(size: side * 0.16, weight: .bold, design: .rounded))
                        .frame(width: side * 0.54)
                        .widgetAccentable()
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
    }
}
#endif
