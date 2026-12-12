import Foundation

enum UsageRanking {
    private struct WindowRank {
        var urgency: Int
        var used: Double
    }

    static func pace(for provider: RelayProvider, history: UsageHistory?, now: Date = .now) -> Pace? {
        guard let window = provider.primaryWindow, window.isMetered else { return nil }
        return pace(for: window, in: provider, history: history, now: now)
    }

    static func pace(for window: RelayWindow, in provider: RelayProvider, history: UsageHistory?, now: Date = .now) -> Pace? {
        guard !provider.isIndividuallyStale(window, now: now) else { return nil }
        return pace(for: window, isStale: !provider.isLive, history: history, now: now)
    }

    static func pace(for window: RelayWindow, isStale: Bool, history: UsageHistory?, now: Date = .now) -> Pace? {
        pace(for: window, isStale: isStale, samples: history?.points ?? [], now: now)
    }

    static func pace(for window: RelayWindow, isStale: Bool, samples: [(date: Date, used: Double)], now: Date = .now) -> Pace? {
        guard !window.isAwaitingReading(at: now) else { return nil }
        return Pace.evaluate(
            used: window.used,
            kind: window.windowKind,
            resetsAt: window.resetsAt,
            startsAt: window.startsAt,
            windowSeconds: window.periodSec,
            samples: samples,
            measured: window.pace,
            isStale: isStale,
            now: now
        )
    }

    static func urgency(_ pace: Pace?) -> Int {
        guard let pace else { return 0 }
        return urgency(severity: pace.severity)
    }

    private static func urgency(severity: Pace.Severity) -> Int {
        switch severity {
        case .critical: return 3
        case .tight: return 2
        case .watch: return 1
        case .none: return 0
        }
    }

    static func limitWarning(for provider: RelayProvider, excluding shownID: String? = nil, now: Date = .now) -> String? {
        guard provider.isLive, let window = provider.windows.first(where: {
            $0.id != provider.primaryWindow?.id && $0.id != shownID && $0.isMetered && $0.used >= 100 && !$0.isAwaitingReading(at: now)
        }) else { return nil }
        return "\(window.displayTitle) limit reached"
    }

    static func urgency(of window: RelayWindow, pace: Pace?) -> Int {
        if window.used >= 100 { return urgency(severity: .critical) }
        return urgency(pace)
    }

    static func leadWindow(for provider: RelayProvider, now: Date = .now, pace: (RelayWindow) -> Pace?) -> RelayWindow? {
        let active = provider.windows.filter { $0.isMetered && !$0.isAwaitingReading(at: now) }
        guard !active.isEmpty else { return provider.primaryWindow }
        let ranked = active.map { window -> (window: RelayWindow, runsOut: Date?, used: Double) in
            let reading = provider.isIndividuallyStale(window, now: now) ? nil : pace(window)
            return (window, reading?.runsOutAt, window.used)
        }
        return ranked.max { lhs, rhs in
            if (lhs.used >= 100) != (rhs.used >= 100) { return lhs.used < 100 }
            switch (lhs.runsOut, rhs.runsOut) {
            case let (left?, right?) where left != right: return left > right
            case (.some, nil): return false
            case (nil, .some): return true
            default: return lhs.used < rhs.used
            }
        }?.window
    }

    static func sorted<Item>(_ items: [Item], provider: (Item) -> RelayProvider, now: Date = .now, pace: (Item) -> Pace?) -> [Item] {
        sorted(items, provider: provider, now: now, windowPace: { item, _ in pace(item) })
    }

    static func sorted<Item>(_ items: [Item], provider: (Item) -> RelayProvider, now: Date = .now, windowPace: (Item, RelayWindow) -> Pace?) -> [Item] {
        let keyed: [(item: Item, metered: Bool, urgency: Int, used: Double, name: String)] = items.map { item in
            let reading = provider(item)
            let active = reading.windows.filter { $0.isMetered && !$0.isAwaitingReading(at: now) }
            let ranks: [WindowRank] = active.map { window in
                let level: Int
                if reading.isLive && window.used >= 100 { level = urgency(severity: .critical) }
                else if reading.isIndividuallyStale(window, now: now) { level = 0 }
                else { level = urgency(windowPace(item, window)) }
                return WindowRank(urgency: level, used: window.used)
            }
            let window = ranks.max { lhs, rhs in
                lhs.urgency == rhs.urgency ? lhs.used < rhs.used : lhs.urgency < rhs.urgency
            }
            return (item: item, metered: window != nil, urgency: window?.urgency ?? 0, used: window?.used ?? 0, name: reading.name)
        }
        return keyed.sorted { lhs, rhs in
            if lhs.metered != rhs.metered { return lhs.metered }
            if lhs.urgency != rhs.urgency { return lhs.urgency > rhs.urgency }
            if lhs.used != rhs.used { return lhs.used > rhs.used }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }.map { $0.item }
    }
}

extension RelayProvider {
    func isIndividuallyStale(_ window: RelayWindow, now: Date) -> Bool {
        guard let observed = window.observedAt else { return false }
        if !observed.timeIntervalSince1970.isFinite || ReadingFreshness.isFuture(observed, now: now) { return true }
        return isLive && ReadingFreshness.isStale(observed, now: now)
    }

    func secondWindow(lead: RelayWindow, now: Date = .now) -> RelayWindow? {
        let others = windows.filter { $0.id != lead.id && $0.isMetered && !$0.isAwaitingReading(at: now) }
        if let primary = primaryWindow, primary.id != lead.id, let match = others.first(where: { $0.id == primary.id }) {
            return match
        }
        return others.first { $0.windowKind == .session } ?? others.max { $0.used < $1.used }
    }

    func leadWindow(now: Date = .now, history: [String: UsageHistory] = [:]) -> RelayWindow? {
        UsageRanking.leadWindow(for: self, now: now) { window in
            UsageRanking.pace(for: window, isStale: !isLive, history: history[window.id], now: now)
        }
    }
}
