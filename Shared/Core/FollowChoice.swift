import Foundation

struct FollowChoice: Equatable, Sendable, Identifiable {
    var window: RelayWindow
    var isFollowing: Bool
    var replaces: [RelayWindow] = []

    var id: String { window.id }

    var title: String {
        let name = WindowNames.inSentence(window.displayTitle)
        if isFollowing { return "Stop following \(name) limit" }
        guard !replaces.isEmpty else { return "Follow \(name) limit" }
        return "Follow \(name) limit instead of \(replaces.map { WindowNames.inSentence($0.displayTitle) }.joined(separator: " and "))"
    }

    var hint: String {
        isFollowing
            ? "Removes the countdown from the Lock Screen"
            : "Shows a countdown to the \(WindowNames.inSentence(window.displayTitle)) reset on the Lock Screen and in the Dynamic Island"
    }
}

extension RelayProvider {
    var followsLimitsSideBySide: Bool {
        id == Provider.grok.rawValue || sharedXConnections != nil
    }

    func followChoices(lead: String?, following: Set<String>, now: Date = .now) -> [FollowChoice] {
        let followed = windows.filter { following.contains($0.id) }
        let limits = quotaWindows + followed.filter { window in !quotaWindows.contains { $0.id == window.id } }
        let ordered = limits.filter { $0.id == lead } + limits.filter { $0.id != lead }
        return ordered.compactMap { window in
            if following.contains(window.id) { return FollowChoice(window: window, isFollowing: true) }
            guard windowToFollow(preferring: window.id, now: now)?.id == window.id else { return nil }
            return FollowChoice(window: window, isFollowing: false, replaces: followsLimitsSideBySide ? [] : followed)
        }
    }
}
