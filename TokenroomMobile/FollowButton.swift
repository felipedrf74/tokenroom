import SwiftUI

struct FollowMenu: View {
    var provider: RelayProvider
    var lead: String?
    var date: Date
    var forecast: (RelayWindow) -> Pace?
    var onError: (String?) -> Void
    @Environment(\.mobileAllowsExternalEffects) private var allowsExternalEffects
    @State private var toggles = 0

    var body: some View {
        let following = allowsExternalEffects ? LiveActivities.followed(in: provider, now: date) : []
        if !provider.followChoices(lead: lead, following: following, now: date).isEmpty {
            Menu(following.isEmpty ? "Follow" : "Following", systemImage: following.isEmpty ? "timer" : "timer.circle.fill") {
                Section("Countdown on the Lock Screen") {
                    FollowButtons(provider: provider, lead: lead, date: date, forecast: forecast) { error in
                        toggles += 1
                        onError(error)
                    }
                }
            }
            .id(toggles)
        }
    }
}

struct FollowButtons: View {
    var provider: RelayProvider
    var lead: String?
    var date: Date
    var forecast: (RelayWindow) -> Pace?
    var onDone: (String?) -> Void = { _ in }
    @Environment(\.mobileAllowsExternalEffects) private var allowsExternalEffects
    @Environment(\.mobileShowsSampleData) private var showsSampleData
    @State private var isUpdating = false

    private static let sampleDataNote = "Turn off sample data to follow your own usage."

    var body: some View {
        let following = allowsExternalEffects ? LiveActivities.followed(in: provider, now: date) : []
        let choices = provider.followChoices(lead: lead, following: following, now: date)
        ForEach(choices.filter { $0.isFollowing || !showsSampleData }) { choice in
            Button(choice.title, systemImage: choice.isFollowing ? "xmark.circle" : "timer") { toggle(choice) }
                .accessibilityHint(choice.hint)
                .disabled(isUpdating)
        }
        if showsSampleData, choices.contains(where: { !$0.isFollowing }) {
            Text(Self.sampleDataNote)
        }
    }

    private func toggle(_ choice: FollowChoice) {
        guard allowsExternalEffects, !isUpdating else { return }
        guard choice.isFollowing || LiveActivities.isEnabled else {
            onDone(LiveActivities.offMessage)
            return
        }
        isUpdating = true
        Task {
            let error = await follow(choice)
            isUpdating = false
            onDone(error)
        }
    }

    private func follow(_ choice: FollowChoice) async -> String? {
        if choice.isFollowing {
            await LiveActivities.stop(provider, window: choice.window)
            return nil
        }
        let started = try? await LiveActivities.start(provider, window: choice.window, pace: forecast(choice.window))
        return started == true ? nil : "Couldn't start the Live Activity."
    }
}
