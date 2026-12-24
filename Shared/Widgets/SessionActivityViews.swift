import ActivityKit
import SwiftUI
import WidgetKit

extension SessionActivityState {
    var percentColor: Color {
        TokenroomTokens.ink(remaining: 100 - used, isStale: isStale)
    }

    var meterColor: Color {
        guard !isStale, awaitingReading != true else { return .secondary }
        return (paceTone ?? (used >= 100 ? .exhausted : .unavailable)).color()
    }

    var statusCue: (text: String, color: Color)? {
        guard !isStale, awaitingReading != true else { return nil }
        if used >= 100 || paceTone == .exhausted {
            return ("Limit reached", TokenroomTokens.criticalText)
        }
        if 100 - used <= TokenroomTokens.criticalRemaining {
            return ("Near limit", TokenroomTokens.criticalText)
        }
        if case .early(let percent) = paceTone {
            if percent >= 80 { return ("High risk", TokenroomTokens.criticalText) }
            if percent >= 35 { return ("Ahead", TokenroomTokens.accentText) }
        }
        if used >= 80 {
            return ("Near limit", TokenroomTokens.accentText)
        }
        return nil
    }
}

private struct SessionWindowSubtitle: View {
    var title: String
    var state: SessionActivityState

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .lineLimit(1)
            if let cue = state.statusCue {
                Text("·")
                Text(cue.text)
                    .fontWeight(.semibold)
                    .foregroundStyle(cue.color)
                    .lineLimit(1)
            }
        }
        .minimumScaleFactor(0.82)
    }
}

struct SessionLockScreenView: View {
    var attributes: SessionActivityAttributes
    var state: SessionActivityAttributes.ContentState
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small {
            HStack(spacing: 8) {
                ProviderMark(providerID: attributes.providerID, monogram: attributes.monogram, tint: attributes.tint, size: 24, showsSharedXPlan: attributes.providerName == XSubscription.name)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(attributes.shortName)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 2)
                        HeadlineValue(state.percentText, size: 15, weight: .semibold, design: .rounded)
                            .foregroundStyle(state.isStale ? Color.secondary : state.percentColor)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(attributes.shortName), \(state.accessibilityPercent)")
                    FlatMeter(used: state.used, pace: attributes.paceMark(for: state), tint: state.meterColor, height: 4, isAwaitingReading: state.awaitingReading == true)
                    SessionResetCaption(state: state, compact: true)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(8)
            .opacity(state.isStale ? 0.7 : 1)
        } else {
            HStack(spacing: 14) {
                ProviderMark(providerID: attributes.providerID, monogram: attributes.monogram, tint: attributes.tint, size: 40, showsSharedXPlan: attributes.providerName == XSubscription.name)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(attributes.providerName)
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        HeadlineValue(state.percentText, style: .title2, signStyle: .footnote, weight: .semibold, design: .rounded)
                            .accessibilityLabel(state.accessibilityPercent)
                            .foregroundStyle(state.isStale ? Color.secondary : state.percentColor)
                    }
                    MeterTrack(usedPercent: state.used, isStale: state.isStale, paceMark: attributes.paceMark(for: state), height: 6, isAwaitingReading: state.awaitingReading == true, tint: state.meterColor)
                    HStack(spacing: 6) {
                        SessionWindowSubtitle(title: attributes.windowTitle, state: state)
                        Spacer(minLength: 6)
                        SessionResetCaption(state: state)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .opacity(state.isStale ? 0.7 : 1)
        }
    }
}

extension SessionActivityAttributes {
    func paceMark(for state: ContentState) -> Double? {
        guard state.awaitingReading != true, !state.isStale, state.resetsAt > .now,
              let length = windowSeconds, length > 0 else { return nil }
        return min(max(1 - state.resetsAt.timeIntervalSinceNow / length, 0), 1)
    }
}

struct SessionResetCaption: View {
    var state: SessionActivityAttributes.ContentState
    var compact = false

    var body: some View {
        if state.awaitingReading == true {
            Text("Reset · awaiting reading")
        } else if state.isStaleBeforeReset, let checkedAt = state.checkedAt {
            if compact {
                Text("As of \(Text(checkedAt, style: .time))")
            } else {
                Text("As of \(Text(checkedAt, style: .time)) · resets \(Text(state.resetsAt, style: .time))")
            }
        } else if compact, let cue = state.statusCue {
            let now = Date.now
            if state.resetsAt > now {
                Text("\(Text(cue.text).fontWeight(.semibold).foregroundStyle(cue.color)) · \(Text(timerInterval: now...state.resetsAt, countsDown: true))")
                    .monospacedDigit()
            } else {
                Text(cue.text)
                    .fontWeight(.semibold)
                    .foregroundStyle(cue.color)
            }
        } else {
            Countdown(resetsAt: state.resetsAt)
        }
    }
}

struct Countdown: View {
    var resetsAt: Date

    var body: some View {
        let now = Date.now
        if resetsAt > now {
            Text("Resets in \(Text(timerInterval: now...resetsAt, countsDown: true))")
                .monospacedDigit()
        } else {
            Text("Reset")
        }
    }
}

extension SessionActivityAttributes.ContentState {
    var accessibilityPercent: String {
        if awaitingReading == true { return "Reset, awaiting reading" }
        let used = "\(ReadingText.usedPercentText(used: used)) percent used"
        if isStaleBeforeReset, let checkedAt {
            return used + ", as of " + checkedAt.formatted(date: .omitted, time: .shortened)
        }
        if isStale { return used + ", stale" }
        guard let warning = paceTone?.warning, !warning.isEmpty else { return used }
        return used + ", " + warning
    }

    var percentText: String {
        awaitingReading == true ? "—" : "\(ReadingText.usedPercentText(used: used))%"
    }
}

enum SessionActivityIslandStyle {
    static func keylineColor(attributes: SessionActivityAttributes, state: SessionActivityAttributes.ContentState) -> Color {
        state.meterColor
    }
}

struct SessionIslandExpandedLeading: View {
    var attributes: SessionActivityAttributes
    var isStale = false

    var body: some View {
        HStack(spacing: 8) {
            ProviderMark(providerID: attributes.providerID, monogram: attributes.monogram, tint: attributes.tint, size: 28, showsSharedXPlan: attributes.providerName == XSubscription.name)
            Text(attributes.shortName)
                .font(.headline)
                .lineLimit(1)
        }
        .opacity(isStale ? 0.7 : 1)
    }
}

struct SessionIslandExpandedTrailing: View {
    var state: SessionActivityAttributes.ContentState

    var body: some View {
        HeadlineValue(state.percentText, style: .title2, signStyle: .footnote, weight: .semibold, design: .rounded)
            .accessibilityLabel(state.accessibilityPercent)
            .foregroundStyle(state.isStale ? Color.secondary : state.percentColor)
    }
}

struct SessionIslandExpandedBottom: View {
    var attributes: SessionActivityAttributes
    var state: SessionActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MeterTrack(usedPercent: state.used, isStale: state.isStale,
                       paceMark: attributes.paceMark(for: state), height: 6, isAwaitingReading: state.awaitingReading == true, tint: state.meterColor)
            HStack(spacing: 6) {
                SessionWindowSubtitle(title: attributes.windowTitle, state: state)
                Spacer(minLength: 6)
                SessionResetCaption(state: state)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .opacity(state.isStale ? 0.7 : 1)
    }
}

struct SessionIslandCompactLeading: View {
    var attributes: SessionActivityAttributes
    var state: SessionActivityAttributes.ContentState

    var body: some View {
        ProviderMark(providerID: attributes.providerID, monogram: attributes.monogram, tint: attributes.tint, size: 18, showsSharedXPlan: attributes.providerName == XSubscription.name)
            .opacity(state.isStale ? 0.6 : 1)
    }
}

struct SessionIslandCompactTrailing: View {
    var state: SessionActivityAttributes.ContentState

    var body: some View {
        Text(state.percentText)
            .accessibilityLabel(state.accessibilityPercent)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(state.isStale ? Color.secondary : state.percentColor)
    }
}

struct SessionIslandMinimal: View {
    var attributes: SessionActivityAttributes
    var state: SessionActivityAttributes.ContentState

    var body: some View {
        if state.awaitingReading == true {
            Text("—")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Reset, awaiting reading")
        } else {
            Gauge(value: min(max(state.used, 0), 100), in: 0...100) {
                Text(attributes.monogram)
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(state.meterColor)
            .opacity(state.isStale ? 0.7 : 1)
            .accessibilityValue(state.accessibilityPercent)
        }
    }
}
