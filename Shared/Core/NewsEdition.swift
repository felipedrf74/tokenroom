import Foundation

enum NewsEditions {
    static let topStoryAge: TimeInterval = 14 * 86_400
    static let retiringHorizon: TimeInterval = 30 * 86_400

    static func isTopStoryDate(_ date: Date, now: Date = .now) -> Bool {
        (0...topStoryAge).contains(now.timeIntervalSince(date))
    }

    static func isRecentModel(_ model: ModelRelease, now: Date = .now) -> Bool {
        isTopStoryDate(model.created, now: now)
    }

    static func kind(of feed: FeedSource) -> String {
        let address = feed.url.absoluteString.lowercased()
        if address.contains("/releases.atom") { return "Releases" }
        if address.contains("changelog") || address.contains("release-notes") { return "Changelog" }
        return "News"
    }

    static let labProviders: [String: Provider] = [
        "anthropic": .anthropicOrg, "openai": .openai, "x-ai": .xaiOrg, "z-ai": .zai,
        "moonshotai": .moonshot, "minimax": .minimax, "deepseek": .deepseek,
    ]
}

extension ModelRelease {
    var contextText: String? {
        contextText(locale: .current)
    }

    func contextText(locale: Locale) -> String? {
        guard let context = contextLength, context > 0 else { return nil }
        return context.formatted(.number.notation(.compactName).locale(locale))
    }
}
