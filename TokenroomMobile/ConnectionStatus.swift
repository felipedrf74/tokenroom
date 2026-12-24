import SwiftUI
import UserNotifications

enum AddChoice: String, Identifiable {
    case plan, key
    var id: String { rawValue }
}

extension MobileStore {
    var addChoices: [AddChoice] {
        canSignInOnIPhone ? [.plan, .key] : [.key]
    }

    var hasConnection: Bool {
        !localProviders.isEmpty || (!sampleMode && !readings.isEmpty)
    }

    var asksForNotifications: Bool {
        hasOnboarded && !sampleMode && hasConnection
    }
}

struct NotificationPermission: ViewModifier {
    let store: MobileStore

    func body(content: Content) -> some View {
        content.onChange(of: store.asksForNotifications, initial: true) { _, asks in
            guard store.drivesDeviceServices, asks else { return }
            Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }
        }
    }
}

struct SyncStatus: Equatable {
    var text: String
    var needsAttention = false
    var canRetry = false
    var isConnected = false

    var tint: Color { needsAttention ? TokenroomTokens.tight : isConnected ? .blue : .gray }

    static func problem(_ text: String, canRetry: Bool = false) -> SyncStatus {
        SyncStatus(text: text, needsAttention: true, canRetry: canRetry)
    }
}

extension MobileStore {
    func syncStatus(usesDevelopmentCloud: Bool = BuildSigning.usesDevelopmentCloud) -> SyncStatus {
        switch relayPhase {
        case .failed: return .problem("Couldn't sync", canRetry: true)
        case .noAccount: return .problem("Signed out", canRetry: true)
        case .unavailable: return SyncStatus(text: "Not available")
        case .idle, .loading: return usesDevelopmentCloud ? .problem("Development cloud") : SyncStatus(text: "Checking…")
        case .ready: break
        }
        if needsNewerApp { return .problem("Update needed") }
        switch sampleMode ? nil : syncHealth.problem(sends: !localProviders.isEmpty || xUsageChoice != .inherited) {
        case .cloudWrite: return .problem("Couldn't send", canRetry: true)
        case .backgroundRefresh: return .problem("Couldn't refresh", canRetry: true)
        case .some: return .problem("Couldn't sync", canRetry: true)
        case nil: break
        }
        return usesDevelopmentCloud ? .problem("Development cloud") : SyncStatus(text: "Connected", isConnected: true)
    }
}
