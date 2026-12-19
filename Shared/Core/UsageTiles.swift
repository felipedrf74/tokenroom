import Foundation

struct UsageTile: Equatable, Sendable {
    var ring: RelayWindow?
    var bar: RelayWindow?
    var balance: RelayWindow?
}

struct CloseWindow: Equatable, Sendable, Identifiable {
    var provider: RelayProvider
    var window: RelayWindow
    var pace: Pace?

    var id: String { provider.id + "/" + window.id }
}

enum UsageTiles {
    static let closeUse = Double(AlertPreferences.supportedThresholds.min() ?? 80)
    static let closeRowLimit = 4

    static func tile(for provider: RelayProvider, now: Date = .now) -> UsageTile {
        tile(for: provider, now: now, pair: provider.weeklyPair(now: now))
    }

    static func tile(for provider: RelayProvider, now: Date, pair: WeeklyPair?) -> UsageTile {
        let metered = provider.displayQuotas(now: now).filter(\.isMetered)
        let session = metered.first { $0.windowKind == .session }
        let ring = metered.first { $0.id == provider.primaryWindowID && $0.windowKind != .session }
            ?? metered.first { $0.windowKind == .weekly }
            ?? metered.first { $0.windowKind != .session }
            ?? session
        let candidates = metered.filter {
            $0.id != ring?.id && !$0.isAwaitingReading(at: now) && !provider.isIndividuallyStale($0, now: now)
        }
        let sessions = candidates.filter { $0.windowKind == .session }
        let bar = sessions.first { $0.id == pair?.otherSessionID }
            ?? sessions.max { $0.used < $1.used }
            ?? (pair == nil ? secondaryMeter(for: provider, candidates: candidates) : nil)
        let balance = ring == nil ? provider.windows.first { !$0.isMetered } : nil
        return UsageTile(ring: ring, bar: bar, balance: balance)
    }

    private static func secondaryMeter(for provider: RelayProvider, candidates: [RelayWindow]) -> RelayWindow? {
        guard provider.supportsQuotaTracks else { return nil }
        return candidates.filter { window in
            switch Provider(rawValue: provider.id) {
            case .claude: window.id.hasPrefix("limit-")
            case .antigravity, .minimax: window.windowKind == .weekly || window.windowKind == .daily
            case .cursor: window.id == "cursor-models" || window.id == "other-models"
            case .copilot: ["premium_interactions", "chat", "completions"].contains(window.id)
            case .grok: window.id == "on-demand"
            case .devin: window.windowKind == .daily
            case .kimiCode, .opencodeGo, .zai: window.windowKind == .monthly
            case .openai:
                window.id == "code-review" || window.id.hasPrefix("extra-")
                    || (window.id == "spend" && (window.amount?.limit ?? 0) > 0)
            default: false
            }
        }.max { $0.used < $1.used }
    }

    static func isClose(_ window: RelayWindow, pace: Pace?) -> Bool {
        guard window.isMetered else { return false }
        if window.used >= closeUse { return true }
        guard let pace else { return false }
        return pace.verdict == .limitReached || pace.runOutNeedsAttention
    }

    static func paces(for provider: RelayProvider, history: [String: UsageHistory], now: Date = .now) -> [Pace?] {
        return provider.windows.map { window in
            guard window.isMetered, !window.isAwaitingReading(at: now) else { return nil }
            return UsageRanking.pace(for: window, in: provider, history: history[window.id], now: now)
        }
    }

    static func closeWindows(in provider: RelayProvider, paces: [Pace?], now: Date = .now) -> [CloseWindow] {
        var found: [CloseWindow] = []
        let quotas = provider.id == Provider.cursor.rawValue ? provider.quotaWindows : nil
        for (window, pace) in zip(provider.windows, paces) where window.isMetered && quotas?.contains(window) != false && !window.isAwaitingReading(at: now) {
            if !provider.isIndividuallyStale(window, now: now), isClose(window, pace: pace) {
                found.append(CloseWindow(provider: provider, window: window, pace: pace))
            }
        }
        return found
    }

    static func closeWindows(_ readings: [(provider: RelayProvider, history: [String: UsageHistory])], now: Date = .now) -> [CloseWindow] {
        mostUrgentFirst(readings.flatMap { reading in
            closeWindows(in: reading.provider, paces: paces(for: reading.provider, history: reading.history, now: now), now: now)
        })
    }

    static func limitingWindow(in provider: RelayProvider, close: [CloseWindow], sharedX: Bool, now: Date) -> RelayWindow? {
        guard provider.isLive, !provider.windows.contains(where: { $0.isAwaitingReading(at: now) }) else { return nil }
        return mostUrgentFirst(close).first { !sharedX || $0.window.id == provider.primaryWindowID }?.window
    }

    static func mostUrgentFirst(_ found: [CloseWindow]) -> [CloseWindow] {
        found.sorted { lhs, rhs in
            let lhsOut = lhs.window.used >= 100 || lhs.pace?.verdict == .limitReached
            let rhsOut = rhs.window.used >= 100 || rhs.pace?.verdict == .limitReached
            if lhsOut != rhsOut { return lhsOut }
            switch (lhs.pace?.runsOutAt, rhs.pace?.runsOutAt) {
            case let (l?, r?) where l != r: return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.window.used > rhs.window.used
            }
        }
    }

    static func ordered<Item>(_ items: [Item], id: (Item) -> String, as order: [String]) -> [Item] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        return items.enumerated()
            .map { (item: $0.element, key: (position[id($0.element)] ?? order.count + $0.offset, $0.offset)) }
            .sorted { $0.key < $1.key }
            .map(\.item)
    }

    static func lead(runsOut: Date, resetsAt: Date) -> String {
        let seconds = max(resetsAt.timeIntervalSince(runsOut), 60)
        let when: String
        if seconds < 3600 {
            when = "\(Int((seconds / 60).rounded())) min"
        } else if seconds < 86_400 {
            let hours = Int((seconds / 3600).rounded())
            when = hours == 1 ? "1 hour" : "\(hours) hours"
        } else {
            let days = Int((seconds / 86_400).rounded())
            when = days == 1 ? "1 day" : "\(days) days"
        }
        return "\(when) before it resets"
    }
}

struct QuotaTracks: Equatable, Sendable {
    let outer: RelayWindow
    let inner: RelayWindow

    func contains(_ window: RelayWindow) -> Bool {
        outer.id == window.id || inner.id == window.id
    }

    func prioritizing(in provider: RelayProvider, now: Date, pace: (RelayWindow) -> Pace?) -> QuotaTracks {
        guard outer.used < 100, inner.used < 100 else { return self }
        func priority(_ window: RelayWindow) -> (Int, Int, Double) {
            let forecast = pace(window)
            guard UsageTiles.isClose(window, pace: forecast) else { return (0, 0, 0) }
            let level = window.used >= 90 ? 3 : window.used >= UsageTiles.closeUse ? 2 : 1
            return (level, forecast?.runOutNeedsAttention == true ? UsageRanking.urgency(forecast) : 0, window.used)
        }
        let candidates = provider.quotaWindows.filter {
            $0.isMetered && !contains($0) && $0.used.isFinite && $0.used >= 0
                && !$0.isAwaitingReading(at: now) && !provider.isIndividuallyStale($0, now: now)
        }
        guard !candidates.isEmpty else { return self }
        var best = inner
        var rank = priority(inner)
        for candidate in candidates {
            let next = priority(candidate)
            if next > rank {
                best = candidate
                rank = next
            }
        }
        return QuotaTracks(outer: outer, inner: best)
    }

    func title(for window: RelayWindow) -> String {
        switch window.id {
        case "gemini-weekly": return "Gemini"
        case "3p-weekly", "other-models": return "Other"
        case "cursor-models": return "Cursor"
        case "cycle": return "Cycle"
        default:
            return window.displayTitle
                .replacingOccurrences(of: " weekly", with: "")
                .replacingOccurrences(of: "Other models", with: "Other")
                .replacingOccurrences(of: "-hour", with: "h")
        }
    }
}

extension RelayProvider {
    func timedQuota(_ window: RelayWindow) -> RelayWindow {
        guard window.windowKind == .pool, window.startsAt == nil, window.periodSec == nil,
              let end = window.resetsAt else { return window }
        let periodID: String
        switch (Provider(rawValue: id), window.id) {
        case (.cursor, "cursor-models"), (.cursor, "other-models"): periodID = "cycle"
        case (.grok, "on-demand"): periodID = "primary"
        default: return window
        }
        guard let cycle = windows.first(where: { $0.id == periodID && $0.resetsAt == end }) else { return window }
        var result = window
        result.periodSec = Pace.windowLength(kind: cycle.windowKind, resetsAt: end, startsAt: cycle.startsAt, windowSeconds: cycle.periodSec)
        return result
    }

    var primaryQuota: RelayWindow? {
        let quotas = quotaWindows
        return quotas.first { $0.id == primaryWindowID } ?? quotas.first
    }

    var quotaWindows: [RelayWindow] {
        guard id == Provider.cursor.rawValue, let cycle = windows.first(where: { $0.id == "cycle" }) else { return windows }
        let groups = windows.filter { $0.id == "cursor-models" || $0.id == "other-models" }
        guard let maximum = groups.map(\.used).max() else { return windows }
        if maximum == 0 && cycle.used > 0 { return [cycle] }
        return maximum == cycle.used ? windows.filter { $0.id != cycle.id } : windows
    }

    func displayQuotas(now: Date) -> [RelayWindow] {
        let quotas = quotaWindows
        let recent = quotas.filter { !isIndividuallyStale($0, now: now) }
        return recent.isEmpty ? quotas : recent
    }

    func pendingQuotas(now: Date) -> [RelayWindow] {
        quotaWindows.filter { $0.isMetered && $0.isAwaitingReading(at: now) }
    }

    fileprivate var supportsQuotaTracks: Bool {
        isLive && (sharedXConnections == nil || (id == Provider.grok.rawValue && windows.contains { $0.id == "on-demand" }))
    }

    func quotaTracks(now: Date) -> QuotaTracks? {
        let pair = weeklyPair(now: now)
        return quotaTracks(now: now, pair: pair, tile: UsageTiles.tile(for: self, now: now, pair: pair))
    }

    func quotaTracks(now: Date, pair: WeeklyPair?, tile: UsageTile) -> QuotaTracks? {
        guard supportsQuotaTracks, ReadingFreshness.tier(self, now: now) != .stale else { return nil }
        let current = quotaWindows.filter {
            $0.isMetered && $0.used.isFinite && $0.used >= 0
                && !$0.isAwaitingReading(at: now) && !isIndividuallyStale($0, now: now)
        }
        guard current.count >= 2 else { return nil }
        if let pair {
            let first = current.first { $0.id == pair.full.id || $0.id == pair.other.id }
            let shortLimit = pair.full.windowKind == .session || pair.full.windowKind == .daily
            if shortLimit || first?.id == pair.other.id {
                return QuotaTracks(outer: pair.other, inner: pair.full)
            }
            return QuotaTracks(outer: pair.full, inner: pair.other)
        }
        func find(_ id: String) -> RelayWindow? { current.first { $0.id == id } }
        if id == Provider.antigravity.rawValue,
           let gemini = find("gemini-weekly") ?? find("gemini-5h"),
           let other = find("3p-weekly") ?? find("3p-5h") {
            return QuotaTracks(outer: gemini, inner: other)
        }
        if id == Provider.cursor.rawValue, let own = find("cursor-models"), let external = find("other-models"), (find("cycle")?.used ?? 0) < 100 {
            return QuotaTracks(outer: own, inner: external)
        }
        guard let ring = tile.ring, let outer = find(ring.id) else { return nil }
        let sibling: RelayWindow?
        switch Provider(rawValue: id) {
        case .claude: sibling = current.first { $0.id.hasPrefix("limit-") }
        case .antigravity, .minimax: sibling = current.first { $0.windowKind == .weekly && $0.id != outer.id }
        default: sibling = nil
        }
        let reached = current.first { $0.id != outer.id && $0.used >= 100 }
        let secondary = reached ?? sibling ?? tile.bar
        guard let secondary, let inner = find(secondary.id), outer.id != inner.id else { return nil }
        return QuotaTracks(outer: outer, inner: inner)
    }
}
