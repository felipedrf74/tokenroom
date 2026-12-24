import Foundation

enum XSubscription {
    static let name = "X Subscription"
    static let extraRoute = "grok-on-demand"
    static let extraName = "Grok extra usage"
    static let members = "Grok Build, Grok Bot & Cursor"
    static let connections: [Provider] = [.grok, .grokBot, .cursor]
    static let preferenceKey = "sharedXSubscriptionSource"

    enum Choice: String {
        case inherited, separate, grok, grokBot, cursor

        var source: Provider? { Provider(rawValue: rawValue) }
        var relayValue: String? { self == .inherited ? nil : rawValue }

        init(source: Provider?) {
            self = source.flatMap { Self(rawValue: $0.rawValue) } ?? .separate
        }

        init(defaults: UserDefaults) {
            self = defaults.string(forKey: XSubscription.preferenceKey).flatMap(Self.init(rawValue:)) ?? .inherited
        }
    }

    static func source(in defaults: UserDefaults) -> Provider? {
        Choice(defaults: defaults).source
    }

    static func includes(_ provider: Provider, using source: Provider?) -> Bool {
        source == nil || provider == source || !connections.contains(provider)
    }

    static func presenting<Item>(_ items: [Item], using source: Provider?, provider: WritableKeyPath<Item, RelayProvider>) -> [Item] {
        guard let source, connections.contains(source),
              let selected = items.first(where: { $0[keyPath: provider].id == source.rawValue }),
              selected[keyPath: provider].primaryWindow?.windowKind == .weekly else { return items }

        let aliases = items.compactMap { item -> String? in
            let id = item[keyPath: provider].id
            guard let connection = Provider(rawValue: id), !includes(connection, using: source) else { return nil }
            return id
        }.sorted()
        return items.compactMap { item in
            let id = item[keyPath: provider].id
            if aliases.contains(id) {
                guard let extra = item[keyPath: provider].grokExtraReading else { return nil }
                var spending = item
                spending[keyPath: provider] = extra
                return spending
            }
            guard id == source.rawValue else { return item }
            var plan = item
            plan[keyPath: provider].name = name
            plan[keyPath: provider].shortName = "X plan"
            plan[keyPath: provider].sharedXConnections = aliases
            return plan
        }
    }
}

extension Collection {
    func reading(for id: String, windowID: String, title: String? = nil, provider: (Element) -> RelayProvider) -> Element? {
        let exact = first { provider($0).id == id && provider($0).linkedWindow(providerID: id, windowID: windowID, title: title) != nil }
        return exact ?? first { provider($0).sharedXConnections?.contains(id) == true
            && provider($0).linkedWindow(providerID: id, windowID: windowID, title: title) != nil }
    }

    func reading(for id: String, provider: WritableKeyPath<Element, RelayProvider>) -> Element? {
        if id == XSubscription.extraRoute {
            guard var item = first(where: { $0[keyPath: provider].grokExtraReading != nil }),
                  let extra = item[keyPath: provider].grokExtraReading else { return nil }
            item[keyPath: provider] = extra
            return item
        }
        return first { $0[keyPath: provider].sharedXConnections?.contains(id) == true } ?? first { $0[keyPath: provider].id == id }
    }
}

extension RelayProvider {
    var usageRoute: String {
        usageRoute(for: primaryWindowID)
    }

    func usageRoute(for windowID: String?) -> String {
        id == Provider.grok.rawValue && windowID == "on-demand" ? XSubscription.extraRoute : id
    }

    var grokExtraReading: RelayProvider? {
        guard id == Provider.grok.rawValue, let extra = windows.first(where: { $0.id == "on-demand" }) else { return nil }
        var result = self
        result.sharedXConnections = nil
        result.windows = [timedQuota(extra)]
        result.primaryWindowID = extra.id
        result.name = XSubscription.extraName
        result.shortName = "Grok Extra"
        return result
    }

    func countsTowardGroup(_ window: RelayWindow) -> Bool {
        sharedXConnections == nil || window.id == primaryWindowID
    }

    func sharedXWeekly(_ window: RelayWindow) -> Bool? {
        sharedXConnections != nil && window.windowKind == .weekly && window.id == primaryWindowID ? true : nil
    }

    func linkedWindow(providerID: String, windowID: String, title: String? = nil) -> RelayWindow? {
        if id == providerID, let exact = windows.first(where: { $0.id == windowID }) { return exact }
        if id == providerID, let twin = WindowIdentity.devinTwin(provider: id, windowID: windowID),
           let renamed = windows.first(where: { $0.id == twin }) {
            return renamed
        }
        if id == providerID, let title, let renamed = WindowIdentity.renamed(provider: id, windowID: windowID, title: title, in: windows) {
            return renamed
        }
        guard id == providerID || sharedXConnections?.contains(providerID) == true,
              let primaryWindow, primaryWindow.windowKind == .weekly else { return nil }
        switch (Provider(rawValue: providerID), windowID) {
        case (.cursor, "cycle"), (.cursor, "weekly"), (.grokBot, "weekly"), (.grok, "primary"): return primaryWindow
        default: return nil
        }
    }
}

extension ProviderStatus {
    var showingGrokExtra: ProviderStatus {
        guard var snapshot, var extra = snapshot.windows.first(where: { $0.id == "on-demand" }) else { return self }
        let provider = RelayProvider(provider: .grok, status: self, checkedAt: snapshot.fetchedAt)
        extra.windowSeconds = provider.timedQuota(RelayWindow(extra)).periodSec
        snapshot.windows = [extra]
        snapshot.usedPercent = extra.usedPercent
        snapshot.resetsAt = extra.resetsAt
        snapshot.primaryTitle = extra.title
        switch self {
        case .live: return .live(snapshot)
        case .stale: return .stale(snapshot)
        case .expired(let hint, _): return .expired(hint, cached: snapshot)
        case .rateLimited(let until, _): return .rateLimited(until: until, cached: snapshot)
        case .unreachable: return .unreachable(cached: snapshot)
        case .unreadable: return .unreadable(cached: snapshot)
        default: return self
        }
    }
}
