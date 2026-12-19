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
}

struct SessionLockScreenView: View {
    var attributes: SessionActivityAttributes
    var state: SessionActivityAttributes.ContentState
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small {
            HStack(spacing: 8) {
                ProviderMark(providerID: attributes.providerID, monogram: attributes.monogram, tint: attributes.tint, size: 24, showsSharedXPlan: attributes.providerName == XSubscription.name)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(attributes.shortName) \(state.percentText)")
                        .accessibilityLabel("\(attributes.shortName), \(state.accessibilityPercent)")
                        .font(.headline)
                        .monospacedDigit()
                    SessionResetCaption(state: state)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        } else {
            HStack(spacing: 14) {
                ProviderMark(providerID: attributes.providerID, monogram: attributes.monogram, tint: attributes.tint, size: 40, showsSharedXPlan: attributes.providerName == XSubscription.name)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(attributes.providerName)
                            .font(.headline)
                        Spacer()
                        Text(state.percentText)
                            .accessibilityLabel(state.accessibilityPercent)
                            .font(.system(.title2, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(state.percentColor)
                    }
                    MeterTrack(usedPercent: state.used, remaining: 100 - state.used, isStale: state.isStale, paceMark: attributes.paceMark(for: state), height: 6, isAwaitingReading: state.awaitingReading == true, tint: state.meterColor)
                    HStack {
                        Text(attributes.windowTitle)
                        Spacer()
                        SessionResetCaption(state: state)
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

    var body: some View {
        if state.awaitingReading == true {
            Text("Reset · awaiting reading")
        } else if state.isStaleBeforeReset, let checkedAt = state.checkedAt {
            Text("As of \(Text(checkedAt, style: .time)) · resets \(Text(state.resetsAt, style: .time))")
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
