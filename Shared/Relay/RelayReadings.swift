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
    static let hedgeDelay: TimeInterval = 1.0

    private enum DirectAttempt: Sendable {
        case ok(CloudRelay.Contents)
        case timedOut
        case failed(any Error)
    }

    static func read(now: Date = .now, known: ReadingCache? = nil,
                     isExtension: Bool = Bundle.main.bundleURL.pathExtension == "appex") async -> Outcome {
        guard let container = RelayAvailability.containerIdentifier else { return .unavailable }
        let relay = CloudRelay.shared(containerIdentifier: container)
        guard let status = try? await relay.accountStatus() else { return .failed }
        if status == .noAccount { return .noAccount }
        guard status == .available else { return .failed }
        return await read(
            known: known,
            isExtension: isExtension,
            contents: { names in
                try await relay.contents(known: names, includeHistory: false, includePreferences: false)
            },
            sources: { names in
                try await relay.sources(named: names)
            }
        )
    }

    static func read(
        known: ReadingCache?,
        isExtension: Bool,
        zoneShare: TimeInterval = RelayReadings.zoneShare,
        extensionShare: TimeInterval = RelayReadings.extensionShare,
        hedgeDelay: TimeInterval = RelayReadings.hedgeDelay,
        contents: @escaping @Sendable ([String]) async throws -> CloudRelay.Contents,
        sources: @escaping @Sendable ([String]) async throws -> CloudRelay.SourceRead,
        clock: @escaping @Sendable () -> Date = { .now }
    ) async -> Outcome {
        let snapshot = known.flatMap { $0.isSample ? nil : $0.relaySnapshot }
        let names = RelaySourceRefresh.names(in: snapshot)
        let share = names.isEmpty ? nil : isExtension ? extensionShare : zoneShare
        let effectiveHedgeDelay = share.map { min(hedgeDelay, $0) } ?? hedgeDelay
        let hedge: Task<CloudRelay.SourceRead?, Never>? = if !names.isEmpty {
            Task {
                if effectiveHedgeDelay > 0 {
                    do { try await Task.sleep(for: .seconds(effectiveHedgeDelay)) }
                    catch { return nil }
                }
                guard !Task.isCancelled else { return nil }
                return try? await sources(names)
            }
        } else {
            nil
        }
        let attempt: DirectAttempt
        if let share {
            attempt = await TimeLimit.run(share, otherwise: DirectAttempt.timedOut) {
                do { return .ok(try await contents(names)) }
                catch { return .failed(error) }
            }
        } else {
            do { attempt = .ok(try await contents(names)) }
            catch { attempt = .failed(error) }
        }
        switch attempt {
        case .ok(let complete):
            hedge?.cancel()
            return .readings(cache(from: complete, now: clock()))
        case .failed(let error) where !CloudRelay.allowsSourcesFallback(after: error):
            hedge?.cancel()
            return .failed
        case .timedOut, .failed:
            guard let snapshot, !names.isEmpty else {
                hedge?.cancel()
                return .failed
            }
            let read: CloudRelay.SourceRead?
            if case .timedOut = attempt, let hedge {
                if let hedged = await hedge.value {
                    read = hedged
                } else {
                    read = try? await sources(names)
                }
            } else {
                hedge?.cancel()
                read = try? await sources(names)
            }
            guard let read, !read.isEmpty else { return .failed }
            let readAt = clock()
            let fallbackContents = RelaySourceRefresh.contents(from: snapshot, histories: known?.historiesBySource ?? [:], read: read, now: readAt)
            var fresh = cache(from: fallbackContents, now: readAt, membershipAt: snapshot.checkedAt,
                              removed: RelaySourceRefresh.removals(of: snapshot, after: read, now: readAt))
            guard read.isComplete else {
                fresh.savedAt = snapshot.checkedAt
                return .partial(fresh)
            }
            return .readings(fresh)
        }
    }

    static func fetch(now: Date = .now) async -> ReadingCache? {
        if case .readings(let cache) = await read(now: now) {
            return cache
        }
        return nil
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
