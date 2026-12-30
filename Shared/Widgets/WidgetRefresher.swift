import CloudKit
import Foundation
import Synchronization

enum WidgetRefresher {
    static let maxAge: TimeInterval = 15 * 60
    static let budget: TimeInterval = 6
    static let readBudget = budget - 1
    static let completeShare: TimeInterval = 2
    static let localLabel = "This iPhone"

    private static let accountObserver = RelayAccountObserver(name: .CKAccountChanged) {
        PhoneCacheAccess.invalidate(in: AppGroup.defaults)
    }

    static func cache(force: Bool = false, now: Date = .now, includeHistory: Bool = true) async -> ReadingCache? {
        await timeline(force: force, now: now, includeHistory: includeHistory).cache
    }

    static func timeline(force: Bool = false, now: Date = .now, includeHistory: Bool = true) async -> WidgetRefreshResult {
        _ = accountObserver
        if AppGroup.defaults.bool(forKey: "sampleMode") {
            return WidgetRefreshResult(cache: SampleData.cache(now: now))
        }
        let cached = PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults)?
            .applyingLocalBudgetReferences(in: AppGroup.defaults)
        if !force, let cached, !cached.needsWidgetRefresh(at: now, maxAge: maxAge, includeHistory: includeHistory) {
            return PhoneCacheAccess.resolveWidgetCacheHit(
                cached,
                at: ReadingCache.defaultURL,
                defaults: AppGroup.defaults,
                queueDirectory: AppGroup.containerURL,
                now: now
            )
        }
        let refreshed = await coalescer.run(includeHistory: includeHistory) {
            await TimeLimit.run(budget, otherwise: WidgetRefreshResult(cache: nil, retryAt: now)) {
                await refresh(previous: cached, now: now, includeHistory: includeHistory)
            }
        }
        let cache = refreshed.cache.flatMap { PhoneCacheAccess.accepts($0, defaults: AppGroup.defaults, at: ReadingCache.defaultURL) ? $0 : nil }
            ?? PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults)?
                .applyingLocalBudgetReferences(in: AppGroup.defaults)
        return WidgetRefreshResult(cache: cache, retryAt: refreshed.retryAt)
    }

    final class RefreshCoalescer: Sendable {
        private struct State {
            var running: (includesHistory: Bool, task: Task<WidgetRefreshResult, Never>)?
        }

        private let state = Mutex(State())

        func run(
            includeHistory: Bool,
            operation: @escaping @Sendable () async -> WidgetRefreshResult
        ) async -> WidgetRefreshResult {
            let task = state.withLock { current -> Task<WidgetRefreshResult, Never> in
                if let running = current.running, running.includesHistory || !includeHistory {
                    return running.task
                }
                let task = Task { await operation() }
                current.running = (includeHistory, task)
                return task
            }
            let result = await task.value
            state.withLock { current in
                if current.running?.task == task {
                    current.running = nil
                }
            }
            return result
        }
    }

    private static let coalescer = RefreshCoalescer()

    struct ReadKey: Hashable, Sendable {
        let generation: String?
        var names: [String] = []
        var membershipAt: Date?
        var cloudReadAt: Date?
    }

    final class InFlightRead<Value: Sendable>: Sendable {
        private struct Pending {
            let id: UUID
            let task: Task<Void, Never>
            var waiters: [UUID: CheckedContinuation<Value, any Error>]
        }

        private let pending = Mutex<[ReadKey: Pending]>([:])

        func run(_ key: ReadKey, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
            let id = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    pending.withLock { reads in
                        guard !Task.isCancelled else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        if reads[key] != nil {
                            reads[key]?.waiters[id] = continuation
                            return
                        }
                        let task = Task {
                            let result: Result<Value, any Error>
                            do {
                                try Task.checkCancellation()
                                result = .success(try await operation())
                            } catch { result = .failure(error) }
                            let completed = self.pending.withLock { reads in
                                reads[key]?.id == id ? reads.removeValue(forKey: key) : nil
                            }
                            completed?.waiters.values.forEach { $0.resume(with: result) }
                        }
                        reads[key] = Pending(id: id, task: task, waiters: [id: continuation])
                    }
                }
            } onCancel: {
                let (waiter, task) = pending.withLock { reads in
                    let waiter = reads[key]?.waiters.removeValue(forKey: id)
                    let task = reads[key]?.waiters.isEmpty == true ? reads.removeValue(forKey: key)?.task : nil
                    return (waiter, task)
                }
                task?.cancel()
                waiter?.resume(throwing: CancellationError())
            }
        }
    }

    private static let accountChecks = InFlightRead<CKAccountStatus>()
    private static let sourceReads = InFlightRead<(read: CloudRelay.SourceRead, startedAt: Date)>()

    private static func queue(_ readings: [QuotaSnapshot], generation: String?, credentials: PhoneCredentials,
                              now: Date) -> HistoryQueueOutcome? {
        try? PhoneCacheAccess.withCurrentCredentials(credentials, at: ReadingCache.defaultURL) {
            guard generation == PhoneCacheAccess.generation(in: AppGroup.defaults) else { throw CacheFileLock.Busy() }
            return PhoneHistory.queue(readings, in: AppGroup.containerURL, generation: generation, now: now,
                                      revisions: credentials.revisions)
        }
    }

    static func refresh(previous: ReadingCache?, now: Date, includeHistory: Bool = true) async -> WidgetRefreshResult {
        let defaults = AppGroup.defaults
        guard let credentials = try? PhoneCredentials.load(at: ReadingCache.defaultURL), credentials.pending.isEmpty else {
            return WidgetRefreshResult(cache: nil, retryAt: now)
        }
        var generation = PhoneCacheAccess.generation(in: defaults)
        let previous = previous.flatMap {
            !$0.isSample && PhoneCacheAccess.accepts($0, defaults: defaults, at: ReadingCache.defaultURL) ? $0 : nil
        }
        let ownID = defaults.string(forKey: "relaySourceID")
        async let relayRead = readRelay(previous: previous, ownID: ownID, generation: generation, includeHistory: includeHistory, now: now)
        async let keyRead = readKeys(defaults: defaults, now: now)
        let (relayResult, (fresh, readings, failures)) = await (relayRead, keyRead)
        guard generation == PhoneCacheAccess.generation(in: defaults) else { return WidgetRefreshResult(cache: nil) }
        let contents = relayResult.contents
        let signedOut = relayResult.signedOut
        if signedOut {
            PhoneCacheAccess.markSignedOut(in: defaults)
            generation = PhoneCacheAccess.generation(in: defaults)
        } else if contents != nil {
            generation = PhoneCacheAccess.markAvailable(in: defaults, expecting: generation)
        }
        let readRetryAt = WidgetRefreshResult.retryDate(cloudRetryAt: relayResult.retryAt,
                                                       keyFailures: Array(failures.values), now: now)
        guard let queued = queue(readings, generation: generation, credentials: credentials, now: now) else {
            return WidgetRefreshResult(cache: nil, retryAt: now)
        }
        let retryAt = queued.retryDate(after: readRetryAt, now: now)
        guard contents != nil || !fresh.isEmpty || signedOut || (previous != nil && !failures.isEmpty) else {
            return WidgetRefreshResult(cache: nil, retryAt: retryAt)
        }

        let ownRecord = contents?.sources.first { $0.id == ownID }?.envelope?.providers.filter { credentials.permitsEcho($0.id) }
        let previousOwn = previous?.localSource?.envelope.providers
            ?? previous?.items.filter { $0.source == localLabel }.map(\.provider) ?? []
        let listed = [
            defaults.array(forKey: "keyedProviders") as? [String],
            (defaults.array(forKey: "sessionProviders") as? [String])?.filter { Provider(rawValue: $0).map(PhoneConnect.productionAllowlist.contains) ?? false },
        ].compactMap(\.self)
        let keyed = listed.isEmpty ? nil : Set(listed.joined())
        var own = fresh
        let order = { (provider: RelayProvider) in Self.readingTime(provider).map { ReadingFreshness.ownOrdering($0, now: now) } ?? .distantPast }
        for provider in (ownRecord ?? []) + previousOwn where !fresh.contains(where: { $0.id == provider.id }) {
            guard keyed?.contains(provider.id) ?? true,
                  let time = Self.readingTime(provider), now.timeIntervalSince(time) < RelayMerge.maxSourceAge
            else { continue }
            if let index = own.firstIndex(where: { $0.id == provider.id }) {
                if order(provider) > order(own[index]) {
                    own[index] = provider
                }
            } else {
                own.append(provider)
            }
        }

        own = own.map { provider in
            guard let id = Provider(rawValue: provider.id) else { return provider }
            let current = provider.applyingBudget(reference: BudgetReferencePreferences.reference(in: defaults, for: id))
            guard let error = failures[id] else { return current }
            return current.retainingAfterFailure(error, at: now)
        }

        var sources = (contents?.sources ?? []).compactMap { source -> RelayMerge.Source? in
            guard source.id != ownID, let envelope = source.envelope else { return nil }
            return RelayMerge.Source(id: source.id, label: source.label, envelope: envelope, kind: CollectorKind(recordKind: source.kind))
        }
        var histories = Self.resolvedHistories(
            fetched: contents?.histories ?? [:],
            sources: sources,
            previous: previous,
            includeHistory: includeHistory,
            signedOut: signedOut
        )
        if contents == nil, !signedOut, let previous {
            for carried in previous.carriedSources(excluding: localLabel) {
                sources.append(carried.source)
                histories[carried.source.id] = carried.history
            }
        }
        let localSource = ownID.map { id in
            RelayMerge.Source(id: id, label: localLabel,
                envelope: RelayEnvelope(producer: "iphone", appVersion: TokenroomIdentity.version, checkedAt: now, providers: own,
                                        sharedXSource: XSubscription.Choice(defaults: defaults).relayValue),
                kind: .thisPhone)
        }
        if let localSource, !own.isEmpty || !sources.isEmpty || localSource.envelope.sharedXSource != nil {
            sources.append(localSource)
            let ownID = localSource.id
            histories[ownID] = RelayHistory(series: PhoneHistory.loadWithPending(from: AppGroup.containerURL, now: now, revisions: credentials.revisions))
        }
        let output = ReadingAssembler.assemble(sources: sources, histories: histories, now: now)
        var cache = ReadingCache(savedAt: now, isSample: false, items: output.connected)
        cache.credentialRevisions = credentials.revisions.isEmpty ? nil : credentials.revisions
        cache.cloudReadAt = signedOut ? now : relayResult.cloudReadAt ?? previous?.cloudReadAt
        cache.historyReadAt = (contents != nil && relayResult.isComplete && relayResult.fetchedHistory) || signedOut
            ? now
            : previous?.historyReadAt
        if let contents {
            cache.relaySnapshot = .init(checkedAt: relayResult.membershipAt ?? now, sources: contents.sources.compactMap { source in
                source.envelope.map { ReadingCache.SourceSnapshot(RelayMerge.Source(
                    id: source.id, label: source.label, envelope: $0, kind: CollectorKind(recordKind: source.kind)
                )) }
            }, removed: relayResult.removed)
        } else if signedOut {
            cache.relaySnapshot = .init(checkedAt: now, sources: [])
        } else {
            cache.relaySnapshot = previous?.relaySnapshot
        }
        cache.localSource = localSource.map(ReadingCache.SourceSnapshot.init)
        do {
            guard let committed = try PhoneCacheAccess.commit(cache, at: ReadingCache.defaultURL, defaults: defaults,
                                                              generation: generation, now: .now) else {
                return WidgetRefreshResult(cache: nil, retryAt: retryAt)
            }
            return WidgetRefreshResult(cache: committed, retryAt: retryAt)
        } catch { return WidgetRefreshResult(cache: nil, retryAt: now) }
    }

    private static func readingTime(_ provider: RelayProvider) -> Date? {
        provider.checkedAt ?? provider.fetchedAt
    }

    struct RelayResult: Sendable {
        var contents: CloudRelay.Contents?
        var signedOut = false
        var isComplete = true
        var fetchedHistory = false
        var retryAt: Date? = nil
        var cloudReadAt: Date? = nil
        var membershipAt: Date? = nil
        var removed: [String: Date]? = nil
    }

    static func resolvedHistories(
        fetched: [String: RelayHistory],
        sources: [RelayMerge.Source],
        previous: ReadingCache?,
        includeHistory: Bool,
        signedOut: Bool
    ) -> [String: RelayHistory] {
        guard !includeHistory, !signedOut, let previous else { return fetched }
        var histories = fetched
        let saved = previous.historiesBySource
        for source in sources where histories[source.id] == nil {
            if let carried = saved[source.id] {
                histories[source.id] = carried
            }
        }
        return histories
    }

    private static func readRelay(previous: ReadingCache?, ownID: String?, generation: String?, includeHistory: Bool, now: Date) async -> RelayResult {
        guard let container = RelayAvailability.containerIdentifier else { return RelayResult() }
        let relay = CloudRelay.shared(containerIdentifier: container)
        let excludedHistory: Set<String> = ownID.map { [$0] } ?? []
        return await readRelay(
            previous: previous,
            now: now,
            generation: generation,
            includeHistory: includeHistory,
            accountStatus: { try await relay.accountStatus() },
            contents: { names in
                try await relay.contents(
                    known: names,
                    includeHistory: includeHistory,
                    includePreferences: false,
                    excludingHistoryFor: excludedHistory
                )
            },
            sources: { names in try await relay.sources(named: names) }
        )
    }

    static func readRelay(
        previous: ReadingCache?,
        now: Date,
        generation: String? = nil,
        includeHistory: Bool = true,
        budget: TimeInterval = WidgetRefresher.readBudget,
        completeShare: TimeInterval = WidgetRefresher.completeShare,
        hedgeDelay: TimeInterval = RelayReadings.hedgeDelay,
        accountStatus: @escaping @Sendable () async throws -> CKAccountStatus,
        contents: @escaping @Sendable ([String]) async throws -> CloudRelay.Contents,
        sources: @escaping @Sendable ([String]) async throws -> CloudRelay.SourceRead,
        clock: @escaping @Sendable () -> Date = { .now }
    ) async -> RelayResult {
        let snapshot = previous?.relaySnapshot
        let names = RelaySourceRefresh.names(in: snapshot)
        let histories = previous?.historiesBySource ?? [:]
        let deadline = clock().addingTimeInterval(budget)
        return await TimeLimit.run(budget, otherwise: RelayResult(retryAt: clock())) {
            do {
                let status = try await accountChecks.run(ReadKey(generation: generation), operation: accountStatus)
                try Task.checkCancellation()
                if status == .noAccount { return RelayResult(signedOut: true) }
                guard status == .available else { return RelayResult(retryAt: clock()) }
                let remaining = max(0, deadline.timeIntervalSince(clock()))
                let fallbackStartedAt = Mutex(now)
                let outcome = await RelayHedgedRead.run(
                    names: snapshot == nil ? [] : names,
                    budget: remaining,
                    share: completeShare,
                    hedgeDelay: hedgeDelay,
                    contents: contents,
                    sources: { names in
                        let key = ReadKey(generation: generation, names: names, membershipAt: snapshot?.checkedAt,
                                          cloudReadAt: previous?.cloudReadAt)
                        let result = try await sourceReads.run(key) {
                            (try await sources(names), now)
                        }
                        fallbackStartedAt.withLock { $0 = result.startedAt }
                        return result.read
                    }
                )
                switch outcome {
                case .complete(let complete):
                    return RelayResult(contents: complete, fetchedHistory: includeHistory, cloudReadAt: now)
                case .fallback(let read):
                    guard let snapshot, !read.isEmpty else { return RelayResult(retryAt: clock()) }
                    let readAt = fallbackStartedAt.withLock { $0 }
                    return RelayResult(contents: RelaySourceRefresh.contents(from: snapshot, histories: histories, read: read, now: now),
                                       isComplete: read.isComplete, fetchedHistory: false, retryAt: read.isComplete ? nil : clock(),
                                       cloudReadAt: read.isComplete ? readAt : nil,
                                       membershipAt: snapshot.checkedAt,
                                       removed: RelaySourceRefresh.removals(of: snapshot, after: read, now: readAt))
                case .failed(let error):
                    throw error
                case .timedOut:
                    return RelayResult(retryAt: clock())
                }
            }
            catch let error as CKError where error.code == .notAuthenticated { return RelayResult(signedOut: true) }
            catch {
                let wait = (error as? CKError)?.retryAfterSeconds ?? 0
                return RelayResult(retryAt: clock().addingTimeInterval(wait))
            }
        }
    }

    private static func readKeys(defaults: UserDefaults, now: Date) async -> (providers: [RelayProvider], readings: [QuotaSnapshot], failures: [Provider: ProviderError]) {
        let keys = APIKeyStore(accessGroup: AppGroup.keychainGroup)
        let gate = KeyFetchGate(defaults: defaults)
        let found = await BlockingIO.run { () -> [Provider] in
            Provider.allCases.filter { $0.readsWithKey && keys.hasKey(for: $0) }
        }
        var claims: [Provider: KeyFetchGate.FetchClaim] = [:]
        for provider in found { claims[provider] = gate.claim(provider, at: now) }
        let providers = found.filter { claims[$0] != nil }
        guard !providers.isEmpty else { return ([], [], [:]) }
        let (snapshots, failures) = await withTaskGroup(of: (Provider, Result<QuotaSnapshot, ProviderError>).self) { group in
            for provider in providers {
                guard let claim = claims[provider] else { continue }
                group.addTask {
                    await (provider, APIKeyClient(provider: provider, keys: keys).fetchWithinBudget(readBudget, onWorkFinished: { result in gate.complete(claim, result: result) }))
                }
            }
            var snapshots: [QuotaSnapshot] = []
            var failures: [Provider: ProviderError] = [:]
            for await (provider, result) in group {
                switch result {
                case .success(let snapshot):
                    snapshots.append(snapshot)
                case .failure(.rateLimited(let until)):
                    failures[provider] = .rateLimited(until: until)
                case .failure(let error):
                    failures[provider] = error
                }
            }
            return (snapshots, failures)
        }
        let readings = providers.compactMap { provider in
            snapshots.first { $0.provider == provider }.map {
                $0.applyingBudget(reference: BudgetReferencePreferences.reference(in: defaults, for: provider))
            }
        }
        return (readings.map { RelayProvider(provider: $0.provider, status: .live($0), checkedAt: $0.fetchedAt) }, readings, failures)
    }
}
