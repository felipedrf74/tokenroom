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
        return pace(for: provider.timedQuota(window), isStale: !provider.isLive, history: history, now: now)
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

    static func limitWarning(for provider: RelayProvider, excluding shownID: String? = nil, tracks: QuotaTracks? = nil, now: Date = .now) -> String? {
        guard provider.isLive, let primary = provider.primaryQuota, let window = provider.quotaWindows.first(where: {
            $0.id != primary.id && $0.id != shownID && tracks?.contains($0) != true
                && $0.isMetered && $0.used >= 100 && !$0.isAwaitingReading(at: now) && !provider.isIndividuallyStale($0, now: now)
        }) else { return nil }
        return "\(window.displayTitle) limit reached"
    }

    static func urgency(of window: RelayWindow, pace: Pace?) -> Int {
        if window.used >= 100 { return urgency(severity: .critical) }
        return urgency(pace)
    }

    static func leadWindow(for provider: RelayProvider, now: Date = .now, pace: (RelayWindow) -> Pace?) -> RelayWindow? {
        let active = provider.displayQuotas(now: now).filter { $0.isMetered && !$0.isAwaitingReading(at: now) }
        guard !active.isEmpty else { return provider.primaryQuota }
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
            let active = reading.displayQuotas(now: now).filter { $0.isMetered && !$0.isAwaitingReading(at: now) }
            let ranks: [WindowRank] = active.map { window in
                let level: Int
                if reading.isIndividuallyStale(window, now: now) { level = 0 }
                else if reading.isLive && window.used >= 100 { level = urgency(severity: .critical) }
                else { level = urgency(windowPace(item, reading.timedQuota(window))) }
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

struct WeeklyPair: Equatable, Sendable {
    let full: RelayWindow
    let other: RelayWindow
    let fullSessions: [RelayWindow]
    let additionalLimits: [RelayWindow]

    let sharedLimit: RelayWindow?

    init(full: RelayWindow, other: RelayWindow, reached: [RelayWindow], sharedLimit: RelayWindow? = nil) {
        self.sharedLimit = sharedLimit
        self.full = full
        self.other = other
        fullSessions = reached.filter { $0.windowKind == .session }
        additionalLimits = reached.filter { $0.id != full.id && $0.windowKind != .session }
    }

    var reachedWindows: [RelayWindow] {
        [full] + fullSessions.filter { $0.id != full.id } + additionalLimits
    }

    var additionalWarning: String? {
        guard !additionalLimits.isEmpty else { return nil }
        return additionalLimits.map { "\($0.displayTitle) limit reached" }.joined(separator: ", ")
    }

    var otherSessionID: String? { Self.sessionID(for: other) }

    static func sessionID(for week: RelayWindow) -> String? {
        switch week.id {
        case "weekly": "session"
        case "gemini-weekly": "gemini-5h"
        case "3p-weekly": "3p-5h"
        case let id where id.hasSuffix("-weekly"): String(id.dropLast("-weekly".count)) + "-interval"
        default: nil
        }
    }

    var blockedSession: RelayWindow? {
        reachedWindows.first { $0.id == otherSessionID }
    }

    var hasBlockedBalance: Bool { sharedLimit != nil || blockedSession != nil }

    var blockNote: String {
        guard let window = sharedLimit ?? blockedSession else { return "" }
        return ", blocked by " + window.displayTitle + " limit"
    }

    var reachedSession: RelayWindow? {
        fullSessions.first { $0.id != otherSessionID }
    }

    private var sessionSuffix: String {
        guard full.windowKind != .session, let session = reachedSession else { return "" }
        return "+" + Self.duration(session)
    }

    static func duration(_ session: RelayWindow) -> String {
        let hours = ((session.periodSec ?? 18_000) / 3600).rounded()
        guard hours.isFinite, hours > 0, hours < 1000 else { return "session" }
        return "\(Int(hours))h"
    }

    var compactReachedName: String {
        let suffix = sessionSuffix
        let room = max(2, 9 - suffix.count)
        let base = fullName.count > room ? String(fullName.prefix(room - 1)) + "…" : fullName
        return base + suffix
    }

    var weeklyDescription: String {
        ([accessibilityText] + (fullSessions + additionalLimits).filter { $0.id != full.id }.map { "\($0.displayTitle) limit reached" }).joined(separator: ", ")
    }

    var fullName: String { Self.shortName(full) }
    var otherName: String { Self.shortName(other) }

    private static func shortName(_ window: RelayWindow) -> String {
        if window.windowKind == .session { return window.displayTitle }
        if window.id == "3p-weekly" || window.id == "other-models" { return "Other" }
        if window.id == "cursor-models" { return "Cursor" }
        let suffix = " weekly"
        return window.title.hasSuffix(suffix) ? String(window.title.dropLast(suffix.count)) : window.title
    }

    var balanceTitle: String { full.windowKind == .weekly ? Self.quotaTitle(other) : otherName }

    private static func quotaTitle(_ window: RelayWindow) -> String {
        if window.id == "weekly", window.title == "Weekly" { return "General" }
        return shortName(window)
    }

    static func remainingPercent(used: Double) -> String {
        if used >= 100 { return "0%" }
        if used <= 0 { return "100%" }
        if used > 99 { return "<1%" }
        if used < 1 { return ">99%" }
        return "\(TokenroomFormat.percentText(100 - used.rounded()))%"
    }

    var remainingFraction: CGFloat { MeterLayout.usedFraction(100 - other.used) }

    var leftPercent: String { Self.remainingPercent(used: other.used) }

    var leftText: String { "\(leftPercent) left" }

    var accessibilityText: String {
        "\(full.displayTitle) 100% used, \(other.displayTitle) \(leftText)\(blockNote)"
    }
}

extension RelayProvider {
    func weeklyPair(now: Date) -> WeeklyPair? {
        guard let provider = Provider(rawValue: id),
              isLive,
              sharedXConnections == nil, ReadingFreshness.tier(self, now: now) != .stale else { return nil }
        let current = quotaWindows.filter {
            $0.isMetered && $0.used.isFinite && $0.used >= 0
                && !$0.isAwaitingReading(at: now) && !isIndividuallyStale($0, now: now)
        }
        let reached = current.filter { $0.used >= 100 }
        guard !reached.isEmpty else { return nil }

        switch provider {
        case .cursor:
            let groups = current.filter { $0.windowKind == .pool && ["cursor-models", "other-models"].contains($0.id) }
            guard let full = groups.first(where: { $0.used >= 100 }),
                  let other = groups.first(where: { $0.used < 100 }) else { return nil }
            let cycle = reached.first { $0.id == "cycle" }
            return WeeklyPair(full: full, other: other, reached: reached, sharedLimit: cycle)
        case .openai, .zai, .kimiCode, .opencodeGo, .devin:
            let periods = current.filter { ["weekly", "session", "daily", "monthly"].contains($0.id) }
            guard let full = periods.first(where: { $0.used >= 100 }),
                  let other = periods.first(where: { $0.used < 100 && $0.windowKind == .weekly })
                    ?? periods.first(where: { $0.used < 100 && $0.windowKind == .monthly }) else { return nil }
            return WeeklyPair(full: full, other: other, reached: reached, sharedLimit: full)
        case .claude, .antigravity, .minimax:
            break
        default:
            return nil
        }
        let weeks = current.filter {
            $0.windowKind == .weekly && (provider != .claude || $0.id == "weekly" || $0.id.hasPrefix("limit-"))
        }
        guard let full = weeks.first(where: { $0.used >= 100 }) else {
            guard let session = reached.first(where: {
                $0.windowKind == .session || (provider == .minimax && $0.windowKind == .daily)
            }) else { return nil }
            let alternative: RelayWindow?
            switch (provider, session.id) {
            case (.claude, "session"):
                alternative = weeks.filter { $0.id.hasPrefix("limit-") }.min { $0.used < $1.used }
            case (.antigravity, "gemini-5h"):
                alternative = weeks.first { $0.id == "3p-weekly" }
            case (.antigravity, "3p-5h"):
                alternative = weeks.first { $0.id == "gemini-weekly" }
            default:
                alternative = nil
            }
            guard let alternative = alternative ?? weeks.first(where: { WeeklyPair.sessionID(for: $0) == session.id }) else { return nil }
            return WeeklyPair(full: session, other: alternative, reached: reached, sharedLimit: provider == .claude ? session : nil)
        }
        let others = weeks.filter { $0.used < 100 && $0.id != full.id }
        guard let other = others.first(where: { $0.id == "weekly" })
            ?? others.min(by: { $0.used < $1.used }) else { return nil }
        let shared = provider == .claude && other.id.hasPrefix("limit-") ? reached.first { $0.id == "weekly" || $0.id == "session" } : nil
        return WeeklyPair(full: full, other: other, reached: reached, sharedLimit: shared)
    }

    func blockingLimit(for window: RelayWindow, now: Date) -> RelayWindow? {
        guard isLive, sharedXConnections == nil, window.used < 100 else { return nil }
        let reached = quotaWindows.filter {
            $0.id != window.id && $0.isMetered && $0.used.isFinite && $0.used >= 100
                && !$0.isAwaitingReading(at: now) && !isIndividuallyStale($0, now: now)
        }
        let blocking = reached.filter { full in
            switch Provider(rawValue: id) {
            case .claude:
                return full.id == "weekly" || full.id == "session"
            case .openai, .zai, .kimiCode, .opencodeGo, .devin:
                let periods = ["weekly", "session", "daily", "monthly"]
                return periods.contains(full.id) && periods.contains(window.id)
            case .cursor:
                return full.id == "cycle"
            case .antigravity, .minimax:
                return WeeklyPair.sessionID(for: full) == window.id || WeeklyPair.sessionID(for: window) == full.id
            default:
                return false
            }
        }
        return blocking.max { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }
    }

    func isIndividuallyStale(_ window: RelayWindow, now: Date) -> Bool {
        guard let observed = window.observedAt else { return false }
        if !observed.timeIntervalSince1970.isFinite || ReadingFreshness.isFuture(observed, now: now) { return true }
        return isLive && ReadingFreshness.isStale(observed, now: now)
    }

    func secondWindow(lead: RelayWindow, now: Date = .now) -> RelayWindow? {
        let others = displayQuotas(now: now).filter { $0.id != lead.id && $0.isMetered && !$0.isAwaitingReading(at: now) }
        if let primary = primaryQuota, primary.id != lead.id, let match = others.first(where: { $0.id == primary.id }) {
            return match
        }
        return others.first { $0.windowKind == .session } ?? others.max { $0.used < $1.used }
    }

    func leadWindow(now: Date = .now, history: [String: UsageHistory] = [:]) -> RelayWindow? {
        UsageRanking.leadWindow(for: self, now: now) { window in
            UsageRanking.pace(for: window, in: self, history: history[window.id], now: now)
        }
    }
}
