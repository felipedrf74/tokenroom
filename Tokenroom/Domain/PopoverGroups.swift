import Foundation

struct PopoverGroups: HoldableGroups {
    struct Entry {
        var provider: Provider
        var reading: RelayProvider
        var paces: [String: Pace] = [:]
        var isShared = false
    }

    var attention: [Provider] = []
    var ready: [Provider] = []
    var unread: [Provider] = []
    var disconnected: [Provider] = []
    var reached: Set<String> = []
    var isChecking = false

    private var usage: UsageGroups { UsageGroups(attention: attention.map(\.rawValue), ready: ready.map(\.rawValue)) }

    var isSplit: Bool { [attention, ready, unread].filter { !$0.isEmpty }.count > 1 }
    var shown: [Provider] { attention + ready + unread }
    var folded: [Provider] { Self.providers(usage.folded) }
    var leading: [Provider] { Self.providers(usage.leading) }
    var foldTitle: String { usage.foldTitle(reached: reached) }

    var moveTitle: String {
        let count = folded.filter { reached.contains($0.rawValue) }.count
        return "Move \(folded.count) up" + (count > 0 ? ", \(count) used up" : "")
    }

    func onScreen(showsAll: Bool, includesOverflow: Bool = false) -> [Provider] {
        let overflow = includesOverflow && !showsAll ? folded : []
        return (showsAll ? attention : leading) + ready + overflow + unread
    }

    func holding(_ latest: PopoverGroups) -> PopoverGroups {
        let known = shown
        let connected = latest.shown
        let present = connected + latest.disconnected
        let wasOpenedUnread = attention.isEmpty && ready.isEmpty
        guard !Set(known).isDisjoint(with: present), !wasOpenedUnread || latest.isChecking else { return latest }
        return PopoverGroups(
            attention: attention.filter(present.contains),
            ready: ready.filter(present.contains),
            unread: unread.filter(present.contains) + Provider.allCases.filter { connected.contains($0) && !known.contains($0) },
            disconnected: latest.disconnected.filter { !known.contains($0) },
            reached: latest.reached,
            isChecking: latest.isChecking
        )
    }

    static func make(_ entries: [Entry], now: Date) -> PopoverGroups {
        let entries = entries.map(sharing)
        let read = entries.filter { !$0.reading.windows.isEmpty || $0.reading.state == "expired" }
        let groups = UsageGroups.make(read.map(\.reading), close: entries.flatMap { closeWindows($0, now: now) }, now: now)
        return PopoverGroups(
            attention: providers(groups.attention),
            ready: providers(groups.ready),
            unread: entries.map(\.provider).filter { provider in !read.contains { $0.provider == provider } },
            reached: groups.reached
        )
    }

    private static func providers(_ ids: [String]) -> [Provider] { ids.compactMap(Provider.init(rawValue:)) }

    static func needsAttention(_ entry: Entry, now: Date) -> Bool {
        !make([entry], now: now).attention.isEmpty
    }

    private static func sharing(_ entry: Entry) -> Entry {
        var entry = entry
        entry.reading.sharedXConnections = entry.isShared ? entry.reading.sharedXConnections ?? [] : nil
        return entry
    }

    private static func closeWindows(_ entry: Entry, now: Date) -> [CloseWindow] {
        UsageTiles.closeWindows(in: entry.reading, paces: entry.reading.windows.map { entry.paces[$0.id] }, now: now)
    }
}

extension QuotaStore {
    var popoverGroups: PopoverGroups {
        let now = presentationNow
        let shared = activeSharedXSource
        var groups = PopoverGroups.make(connectedProviders.map { provider in
            PopoverGroups.Entry(
                provider: provider,
                reading: RelayProvider(provider: provider, status: presentationStatus(for: provider, at: now), checkedAt: lastChecked(provider)),
                paces: windowPaces(for: provider, now: now),
                isShared: shared == provider
            )
        }, now: now)
        groups.disconnected = disconnectedProviders
        groups.isChecking = isRefreshing
        return groups
    }
}
