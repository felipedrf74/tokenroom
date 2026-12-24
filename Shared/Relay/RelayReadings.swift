import Foundation

enum RelayReadings {
    #if os(watchOS)
    static var accountDefaults: UserDefaults? { AppGroup.defaults }
    #else
    static var accountDefaults: UserDefaults? { nil }
    #endif

    static func cached(at url: URL?) -> ReadingCache? {
        if let defaults = accountDefaults { return WatchCacheAccess.load(at: url, defaults: defaults) }
        return url.flatMap(ReadingCache.load)
    }
    enum Outcome: Sendable {
        case readings(ReadingCache)
        case partial(ReadingCache)
        case noAccount
        case unavailable
        case failed
    }

    static func accountCheck() async -> RelayAccountCheck {
        guard let container = RelayAvailability.containerIdentifier else { return .unavailable }
        guard let status = try? await CloudRelay.shared(containerIdentifier: container).accountStatus() else { return .failed }
        switch status {
        case .available: return .available
        case .noAccount: return .noAccount
        default: return .failed
        }
    }

    static let zoneShare: TimeInterval = 7
    static let extensionShare: TimeInterval = 2
    static let appBudget: TimeInterval = 10
    static let extensionBudget: TimeInterval = 5
    static let hedgeDelay: TimeInterval = 1.0

    static func read(now: Date = .now, known: ReadingCache? = nil,
                     isExtension: Bool = Bundle.main.bundleURL.pathExtension == "appex",
                     budget: TimeInterval? = nil) async -> Outcome {
        guard let container = RelayAvailability.containerIdentifier else { return .unavailable }
        let relay = CloudRelay.shared(containerIdentifier: container)
        let totalBudget = budget ?? (isExtension ? extensionBudget : appBudget)
        let deadline = Date.now.addingTimeInterval(totalBudget)
        return await TimeLimit.run(totalBudget, otherwise: .failed) {
            guard let status = try? await relay.accountStatus() else { return .failed }
            if status == .noAccount { return .noAccount }
            guard status == .available else { return .failed }
            let remaining = max(0, deadline.timeIntervalSinceNow)
            return await read(
                known: known,
                isExtension: isExtension,
                budget: remaining,
                contents: { names in
                    try await relay.contents(known: names, includeHistory: false, includePreferences: false)
                },
                sources: { names in
                    try await relay.sources(named: names)
                }
            )
        }
    }

    static func read(
        known: ReadingCache?,
        isExtension: Bool,
        zoneShare: TimeInterval = RelayReadings.zoneShare,
        extensionShare: TimeInterval = RelayReadings.extensionShare,
        hedgeDelay: TimeInterval = RelayReadings.hedgeDelay,
        budget: TimeInterval? = nil,
        contents: @escaping @Sendable ([String]) async throws -> CloudRelay.Contents,
        sources: @escaping @Sendable ([String]) async throws -> CloudRelay.SourceRead,
        clock: @escaping @Sendable () -> Date = { .now }
    ) async -> Outcome {
        let snapshot = known.flatMap { $0.isSample ? nil : $0.relaySnapshot }
        let names = RelaySourceRefresh.names(in: snapshot)
        let share = isExtension ? extensionShare : zoneShare
        let totalBudget = budget ?? max(share, isExtension ? extensionBudget : appBudget)
        let outcome = await RelayHedgedRead.run(
            names: snapshot == nil ? [] : names,
            budget: totalBudget,
            share: share,
            hedgeDelay: hedgeDelay,
            contents: contents,
            sources: sources
        )
        switch outcome {
        case .complete(let complete):
            return .readings(cache(from: complete, now: clock()))
        case .fallback(let read):
            guard let snapshot, !read.isEmpty else { return .failed }
            let readAt = clock()
            let fallbackContents = RelaySourceRefresh.contents(from: snapshot, histories: known?.historiesBySource ?? [:], read: read, now: readAt)
            var fresh = cache(from: fallbackContents, now: readAt, membershipAt: snapshot.checkedAt,
                              removed: RelaySourceRefresh.removals(of: snapshot, after: read, now: readAt))
            guard read.isComplete else {
                fresh.savedAt = snapshot.checkedAt
                return .partial(fresh)
            }
            return .readings(fresh)
        case .failed, .timedOut:
            return .failed
        }
    }

    static func cache(from contents: CloudRelay.Contents, now: Date = .now, membershipAt: Date? = nil,
                      removed: [String: Date]? = nil) -> ReadingCache {
        let sources = contents.sources.compactMap { source in
            source.envelope.map { RelayMerge.Source(id: source.id, label: source.label, envelope: $0, kind: CollectorKind(recordKind: source.kind)) }
        }
        let output = ReadingAssembler.assemble(sources: sources, histories: contents.histories, now: now)
        return ReadingCache(savedAt: now, isSample: false, items: output.connected,
                            relaySnapshot: .init(checkedAt: membershipAt ?? now, sources: sources.map(ReadingCache.SourceSnapshot.init),
                                                 removed: removed))
    }

    static func cache(at url: URL?, maxAge: TimeInterval, budget: TimeInterval, now: Date = .now) async -> ReadingCache? {
        let known = cached(at: url)
        return await cache(at: url, maxAge: maxAge, budget: budget, now: now,
                           defaults: accountDefaults, readOutcome: { await read(now: now, known: known) })
    }

    static func cache(
        at url: URL?, maxAge: TimeInterval, budget: TimeInterval, now: Date,
        defaults: UserDefaults?, readOutcome: @escaping @Sendable () async -> Outcome
    ) async -> ReadingCache? {
        let cutoff = defaults?.object(forKey: WatchCacheAccess.cutoffKey) as? Date
        let cached = if let defaults { WatchCacheAccess.load(at: url, defaults: defaults) } else { url.flatMap(ReadingCache.load) }
        if let cached, isRecent(cached, maxAge: maxAge, now: now) { return cached.presented(at: now) }
        let outcome = await TimeLimit.run(budget, otherwise: .failed, readOutcome)
        guard defaults == nil || (defaults?.object(forKey: WatchCacheAccess.cutoffKey) as? Date) == cutoff else { return nil }
        switch outcome {
        case .readings(let fresh), .partial(let fresh):
            guard cutoff.map({ fresh.savedAt > $0 }) != false else { return nil }
            if let defaults { WatchCacheAccess.noteAccountAvailable(in: defaults) }
            let merged = cached?.mergingUpdate(fresh, now: now) ?? fresh
            if let defaults { try? WatchCacheAccess.saveValidated(merged, at: url, defaults: defaults, cutoff: cutoff) }
            else if let url { try? merged.save(to: url) }
            return merged.presented(at: now)
        case .noAccount:
            if let defaults, !WatchCacheAccess.confirmNoAccount(in: defaults, at: now) {
                return WatchCacheAccess.load(at: url, defaults: defaults)?.presented(at: now)
                    ?? ReadingCache(savedAt: now, isSample: false, items: [])
            }
            let empty = ReadingCache(savedAt: now, isSample: false, items: [])
            if let url { try? empty.save(to: url) }
            return empty
        case .failed, .unavailable:
            let retained = if let defaults { WatchCacheAccess.load(at: url, defaults: defaults) } else { url.flatMap(ReadingCache.load) }
            return retained?.presented(at: now)
        }
    }

    static func cache(
        at url: URL?, maxAge: TimeInterval, budget: TimeInterval, now: Date,
        read: @escaping @Sendable () async -> ReadingCache?
    ) async -> ReadingCache? {
        await cache(at: url, maxAge: maxAge, budget: budget, now: now, defaults: nil,
                    readOutcome: { (await read()).map(Outcome.readings) ?? .failed })
    }

    #if DEBUG
    static let keepsSamples = true
    #else
    static let keepsSamples = false
    #endif

    static func isRecent(_ cached: ReadingCache, maxAge: TimeInterval, now: Date, keepsSamples: Bool = RelayReadings.keepsSamples) -> Bool {
        (keepsSamples && cached.isSample)
            || ((0..<maxAge).contains(now.timeIntervalSince(cached.savedAt)) && !cached.nearsStale(at: now))
    }
}
