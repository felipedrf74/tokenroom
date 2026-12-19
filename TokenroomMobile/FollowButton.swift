import SwiftUI

struct FollowButton: View {
    var provider: RelayProvider
    var forecast: (RelayWindow) -> Pace?
    var preferring: String? = nil
    var isCompact = false
    var onError: (String?) -> Void = { _ in }
    @Environment(\.mobileAllowsExternalEffects) private var allowsExternalEffects
    @Environment(\.mobileShowsSampleData) private var showsSampleData
    @State private var isUpdating = false

    private static let sampleDataNote = "Turn off Sample Data to follow your own usage."

    var body: some View {
        if let window = LiveActivities.candidate(in: provider, preferring: preferring), preferring == nil || window.id == preferring {
            let following = allowsExternalEffects && LiveActivities.activity(for: provider, window: window) != nil
            Group {
                if showsSampleData && !following {
                    if !isCompact {
                        Text(Self.sampleDataNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        toggle(window, stopping: following)
                    } label: {
                        Label(following ? (isCompact ? "Stop" : "Stop Following") : (isCompact ? "Follow" : "Follow on Lock Screen"), systemImage: following ? "xmark.circle" : "timer")
                    }
                    .accessibilityHint(following ? "Removes the countdown from the Lock Screen" : "Shows a countdown to the \(WindowNames.inSentence(window.displayTitle)) reset on the Lock Screen and in the Dynamic Island")
                }
            }
            .disabled(isUpdating)
        }
    }

    private func toggle(_ window: RelayWindow, stopping: Bool) {
        guard allowsExternalEffects, !isUpdating else { return }
        if stopping {
            isUpdating = true
            Task {
                await LiveActivities.stop(provider, window: window)
                isUpdating = false
            }
            return
        }
        guard !showsSampleData else {
            onError(LiveActivities.sampleDataMessage)
            return
        }
        guard LiveActivities.isEnabled else {
            onError("Live Activities are off for Tokenroom. Turn them on in Settings › Tokenroom.")
            return
        }
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                let started = try await LiveActivities.start(provider, window: window, pace: forecast(window))
                onError(started ? nil : "Couldn't start the Live Activity.")
            } catch {
                onError("Couldn't start the Live Activity.")
            }
        }
    }
}
