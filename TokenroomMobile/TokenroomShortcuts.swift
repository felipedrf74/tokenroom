import AppIntents

struct TokenroomShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshPhoneUsageIntent(),
            phrases: ["Refresh my usage in \(.applicationName)"],
            shortTitle: "Refresh iPhone Usage",
            systemImageName: "arrow.clockwise"
        )
        AppShortcut(
            intent: FollowUsageIntent(),
            phrases: [
                "Follow usage in \(.applicationName)",
                "Follow my limit in \(.applicationName)",
            ],
            shortTitle: "Follow Usage",
            systemImageName: "timer"
        )
    }
}

struct RefreshPhoneUsageIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh iPhone Usage"
    static let description = IntentDescription("Check plans and API keys connected on this iPhone when due.")
    static var supportedModes: IntentModes { .background }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog: IntentDialog
        switch await MobileRuntime.sharedStore.refreshFromShortcut() {
        case .updated: dialog = "New usage readings are available."
        case .unchanged: dialog = "No new readings were confirmed."
        case .unavailable: dialog = "Open Tokenroom to check your iPhone connections."
        case .busy: dialog = "Tokenroom is already checking usage."
        case .timedOut: dialog = "The check timed out. Open Tokenroom for the latest readings."
        }
        return .result(dialog: dialog)
    }
}
