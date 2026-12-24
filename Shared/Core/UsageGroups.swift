import Foundation

struct PlanLimit: Equatable, Sendable, Identifiable {
    var window: RelayWindow
    var pace: Pace?
    var isClose: Bool
    var isAwaiting: Bool
    var isCurrent: Bool
    var blockedBy: RelayWindow?

    var id: String { window.id }

    var isReached: Bool { isCurrent && (window.used >= 100 || pace?.verdict == .limitReached) }

    init(_ window: RelayWindow, in provider: RelayProvider, pace: Pace?, isClose: Bool, now: Date) {
        self.window = window
        self.pace = pace
        self.isClose = isClose
        isAwaiting = window.isAwaitingReading(at: now)
        isCurrent = provider.isLive && !isAwaiting && !provider.isIndividuallyStale(window, now: now)
        blockedBy = isCurrent ? provider.blockingLimit(for: window, now: now) : nil
    }

    var blockNote: String? {
        blockedBy.map { "Blocked by \(WindowNames.inSentence($0.displayTitle)) limit" }
    }
}

struct PlanSummary: Equatable, Sendable {
    var lead: PlanLimit?
    var others: [PlanLimit] = []
    var balance: RelayWindow?
    var tracks: QuotaTracks?

    init(_ provider: RelayProvider, close: [CloseWindow], tracks: QuotaTracks?, now: Date, pace: (RelayWindow) -> Pace?) {
        let quotas = provider.displayQuotas(now: now).filter { $0.isMetered && $0.used.isFinite }
        guard !quotas.isEmpty else {
            balance = provider.windows.first { !$0.isMetered }
            return
        }
        let urgent = UsageTiles.mostUrgentFirst(close).map(\.window)
        let leading = urgent.filter(provider.countsTowardGroup)
        let limits = quotas.map { window in
            PlanLimit(window, in: provider, pace: pace(window), isClose: urgent.contains { $0.id == window.id }, now: now)
        }
        let tightest = limits.filter { !$0.isAwaiting && provider.countsTowardGroup($0.window) }.max { $0.window.used < $1.window.used }
        let lead = leading.lazy.compactMap { window in limits.first { $0.id == window.id } }.first
            ?? tightest ?? limits.first { $0.id == provider.primaryWindowID } ?? limits[0]
        self.lead = lead
        others = limits.filter { $0.id != lead.id }
        self.tracks = tracks.flatMap { $0.contains(lead.window) ? $0 : nil }
    }

    var isReached: Bool { lead?.isReached == true }
}

struct UsageGroups: Equatable, Sendable {
    static let attentionLimit = 3

    var attention: [String] = []
    var ready: [String] = []
    var reached: Set<String> = []

    var folded: [String] { ready.isEmpty ? [] : Array(attention.dropFirst(Self.attentionLimit)) }
    var leading: [String] { ready.isEmpty ? attention : Array(attention.prefix(Self.attentionLimit)) }

    func foldTitle(reached: Set<String>) -> String {
        let usedUp = folded.filter(reached.contains).count
        return "Show \(folded.count) more" + (usedUp > 0 ? ", \(usedUp) used up" : "")
    }

    static func make(_ providers: [RelayProvider], close: [CloseWindow], now: Date) -> UsageGroups {
        let shown = Set(providers.map(\.id))
        let close = UsageTiles.mostUrgentFirst(close).filter { shown.contains($0.provider.id) && $0.provider.countsTowardGroup($0.window) }
        let live = close.filter(\.provider.isLive)
        let reached = live.filter(\.isReached).map(\.provider.id)
        let expired = providers.filter { $0.state == "expired" }.map(\.id)
        var groups = UsageGroups(reached: Set(reached))
        for id in reached + expired + live.map(\.provider.id) + close.map(\.provider.id) where !groups.attention.contains(id) {
            groups.attention.append(id)
        }
        groups.ready = mostRoomFirst(providers.filter { !groups.attention.contains($0.id) }, now: now).map(\.id)
        return groups
    }

    static func mostRoomFirst(_ providers: [RelayProvider], now: Date) -> [RelayProvider] {
        providers.map { (provider: $0, rank: readiness($0, now: now)) }
            .enumerated()
            .sorted { lhs, rhs in
                let left = lhs.element.rank, right = rhs.element.rank
                if left.tier != right.tier { return left.tier < right.tier }
                if left.room != right.room { return left.room > right.room }
                return lhs.offset < rhs.offset
            }
            .map(\.element.provider)
    }

    func holding(_ latest: UsageGroups) -> UsageGroups {
        let present = Set(latest.attention + latest.ready)
        let known = Set(attention + ready)
        guard !present.isDisjoint(with: known) else { return latest }
        let moved = latest.attention.filter { latest.reached.contains($0) && !reached.contains($0) }
        let placed = known.union(moved)
        func kept(_ ids: [String]) -> [String] { ids.filter { present.contains($0) && !moved.contains($0) } }
        func arrived(_ ids: [String]) -> [String] { ids.filter { !placed.contains($0) } }
        return UsageGroups(
            attention: moved + kept(attention) + arrived(latest.attention),
            ready: kept(ready) + arrived(latest.ready),
            reached: reached.union(latest.reached).intersection(present)
        )
    }

    static func readiness(_ provider: RelayProvider, now: Date) -> (tier: Int, room: Double) {
        let metered = provider.displayQuotas(now: now).filter { $0.isMetered && $0.used.isFinite }
        let active = metered.filter { !$0.isAwaitingReading(at: now) }
        guard !metered.isEmpty else { return (provider.isLive ? 1 : 3, 0) }
        let room = 100 - (active.map(\.used).max() ?? 100)
        if !provider.isLive || metered.allSatisfy({ provider.isIndividuallyStale($0, now: now) }) { return (3, room) }
        return active.count == metered.count ? (0, room) : (2, room)
    }
}

protocol HoldableGroups: Equatable {
    init()
    func holding(_ latest: Self) -> Self
}

extension UsageGroups: HoldableGroups {}

struct HeldGroups<Groups: HoldableGroups, Choice: Equatable>: Equatable {
    private(set) var groups = Groups()
    private var choice: Choice?

    init() {}

    func showing(_ latest: Groups, for choice: Choice) -> HeldGroups {
        var next = self
        next.groups = self.choice == choice ? groups.holding(latest) : latest
        next.choice = choice
        return next
    }
}

typealias HeldUsageGroups<Choice: Equatable> = HeldGroups<UsageGroups, Choice>
