import Foundation

struct WatchResetSoonState: Equatable, Sendable {
    let isAwaiting: Bool
    let isStale: Bool
    let isLive: Bool
    let staleCheckedAt: Date?

    init(provider: RelayProvider, window: RelayWindow, date: Date) {
        let awaiting = window.isAwaitingReading(at: date)
        let stale = !provider.isLive || provider.isIndividuallyStale(window, now: date)
        isAwaiting = awaiting
        isStale = stale
        isLive = !stale && !awaiting
        if stale, let checked = provider.effectiveCheckedAt(for: window), !ReadingFreshness.isFuture(checked, now: date) {
            staleCheckedAt = checked
        } else {
            staleCheckedAt = nil
        }
    }

    func staleFooter(now: Date, timeZone: TimeZone = .current) -> String {
        staleCheckedAt.map { ReadingText.asOf($0, now: now, timeZone: timeZone) } ?? "Stale"
    }
}

struct WatchStandardRowPresentation: Equatable, Sendable {
    static let subtitleLineLimit = 2
    let statusText: String?
    let isResetText: Bool

    static func shortReset(_ window: RelayWindow, now: Date) -> String? {
        guard !window.isAwaitingReading(at: now), let resetsAt = window.resetsAt else { return nil }
        if window.windowKind == .billingCycle || window.windowKind == .monthly {
            return resetsAt > now ? resetsAt.formatted(.dateTime.month(.abbreviated).day()) : "Reset due"
        }
        return UsageFacts.countdown(to: resetsAt, now: now)
    }

    static func staleStatus(provider: RelayProvider, date: Date) -> String? {
        guard !provider.isLive else { return nil }
        let status = provider.state == "expired" ? "Expired" : "Stale"
        let checked = (provider.checkedAt ?? provider.fetchedAt).map { " · \(RelativeTime.ago($0, now: date))" } ?? ""
        return "\(status)\(checked)"
    }

    init(provider: RelayProvider, window: RelayWindow?, date: Date) {
        if window?.isAwaitingReading(at: date) == true {
            statusText = "Reset · awaiting reading"
            isResetText = false
        } else if let stale = Self.staleStatus(provider: provider, date: date) {
            statusText = stale
            isResetText = false
        } else if let window, let reset = Self.shortReset(window, now: date) {
            statusText = reset
            isResetText = true
        } else {
            statusText = nil
            isResetText = false
        }
    }
}

struct WatchPairedRowPresentation: Equatable, Sendable {
    enum MetaTone: Equatable, Sendable {
        case secondary
        case critical
        case primary
    }

    let tracks: QuotaTracks
    let headerMeta: String?
    let headerMetaAccessibilityLabel: String?
    let headerMetaTone: MetaTone

    static func promotedTracks(provider: RelayProvider, window: RelayWindow, tracks: QuotaTracks, date: Date) -> QuotaTracks {
        guard !tracks.contains(window),
              window.id != tracks.outer.id,
              window.isMetered,
              window.used.isFinite,
              window.used >= 0,
              !window.isAwaitingReading(at: date),
              !provider.isIndividuallyStale(window, now: date)
        else { return tracks }
        return QuotaTracks(outer: tracks.outer, inner: window)
    }

    init(provider: RelayProvider, window: RelayWindow, tracks: QuotaTracks, date: Date) {
        let resolvedTracks = Self.promotedTracks(provider: provider, window: window, tracks: tracks, date: date)
        self.tracks = resolvedTracks

        let extraFullWindows: [RelayWindow] = provider.isLive ? provider.quotaWindows.filter {
            $0.id != provider.primaryQuota?.id && !resolvedTracks.contains($0)
                && $0.isMetered && $0.used >= 100
                && !$0.isAwaitingReading(at: date) && !provider.isIndividuallyStale($0, now: date)
        } : []

        if let firstFull = extraFullWindows.first {
            let short = resolvedTracks.title(for: firstFull)
            if extraFullWindows.count > 1 {
                headerMeta = "\(short) +\(extraFullWindows.count - 1) full"
                headerMetaAccessibilityLabel = extraFullWindows.map { "\($0.displayTitle) limit reached" }.joined(separator: ", ")
            } else {
                headerMeta = "\(short) full"
                headerMetaAccessibilityLabel = "\(firstFull.displayTitle) limit reached"
            }
            headerMetaTone = .critical
        } else if window.isAwaitingReading(at: date) {
            headerMeta = resolvedTracks.contains(window) ? "Reset" : "\(resolvedTracks.title(for: window)) reset"
            headerMetaAccessibilityLabel = "\(window.displayTitle), \(ReadingText.awaitingReading)"
            headerMetaTone = .secondary
        } else if !resolvedTracks.contains(window) {
            let headline = ReadingText.headline(window, now: date)
            headerMeta = "\(resolvedTracks.title(for: window)) \(headline)"
            headerMetaAccessibilityLabel = "\(window.displayTitle) \(headline)"
            headerMetaTone = provider.isLive && !provider.isIndividuallyStale(window, now: date) && 100 - window.used <= TokenroomTokens.criticalRemaining ? .critical : .primary
        } else if let reset = WatchStandardRowPresentation.shortReset(window, now: date) {
            headerMeta = reset
            if window.windowKind == .billingCycle || window.windowKind == .monthly {
                headerMetaAccessibilityLabel = (window.resetsAt.map { $0 > date } == true)
                    ? "\(window.displayTitle) resets \(reset)"
                    : "\(window.displayTitle) reset due"
            } else {
                headerMetaAccessibilityLabel = "\(window.displayTitle) resets in \(reset)"
            }
            headerMetaTone = .secondary
        } else {
            headerMeta = nil
            headerMetaAccessibilityLabel = nil
            headerMetaTone = .secondary
        }
    }
}
