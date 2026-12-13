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

    static func cache(force: Bool = false, now: Date = .now) async -> ReadingCache? {
        await timeline(force: force, now: now).cache
    }

    static func timeline(force: Bool = false, now: Date = .now) async -> WidgetRefreshResult {
        _ = accountObserver
        if AppGroup.defaults.bool(forKey: "sampleMode") {
            return WidgetRefreshResult(cache: SampleData.cache(now: now))
        }
        let cached = PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults)?
            .applyingLocalBudgetReferences(in: AppGroup.defaults)
        if !force, let cached, !cached.needsWidgetRefresh(at: now, maxAge: maxAge) {
            let credentials = PhoneCredentials(revisions: cached.credentialRevisions ?? [:])
            guard let waiting = queue([], generation: cached.accountGeneration, credentials: credentials, now: now),
                  PhoneCacheAccess.accepts(cached, defaults: AppGroup.defaults, at: ReadingCache.defaultURL) else {
                let visible = PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults)?
                    .applyingLocalBudgetReferences(in: AppGroup.defaults)
                return WidgetRefreshResult(cache: visible, retryAt: now)
            }
            return WidgetRefreshResult(cache: cached, retryAt: waiting.retryDate(after: nil, now: now))
        }
        let task = running.withLock { running -> Task<WidgetRefreshResult, Never> in
            if let running {
                return running
            }
            let task = Task {
                await TimeLimit.run(budget, otherwise: WidgetRefreshResult(cache: nil, retryAt: now)) {
                    await refresh(previous: cached, now: now)
                }
            }
            running = task
            return task
        }
        let refreshed = await task.value
        running.withLock { running in
            if running == task {
                running = nil
            }
        }
        let cache = refreshed.cache.flatMap { PhoneCacheAccess.accepts($0, defaults: AppGroup.defaults, at: ReadingCache.defaultURL) ? $0 : nil }
            ?? PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults)?
                .applyingLocalBudgetReferences(in: AppGroup.defaults)
        return WidgetRefreshResult(cache: cache, retryAt: refreshed.retryAt)
    }

    private static let running = Mutex<Task<WidgetRefreshResult, Never>?>(nil)

    private static func queue(_ readings: [QuotaSnapshot], generation: String?, credentials: PhoneCredentials,
                              now: Date) -> HistoryQueueOutcome? {
        try? PhoneCacheAccess.withCurrentCredentials(credentials, at: ReadingCache.defaultURL) {
            guard generation == PhoneCacheAccess.generation(in: AppGroup.defaults) else { throw CacheFileLock.Busy() }
            return PhoneHistory.queue(readings, in: AppGroup.containerURL, generation: generation, now: now,
                                      revisions: credentials.revisions)
        }
    }

    static func refresh(previous: ReadingCache?, now: Date) async -> WidgetRefreshResult {
        let defaults = AppGroup.defaults
        guard let credentials = try? PhoneCredentials.load(at: ReadingCache.defaultURL), credentials.pending.isEmpty else {
            return WidgetRefreshResult(cache: nil, retryAt: now)
        }
        var generation = PhoneCacheAccess.generation(in: defaults)
        let previous = previous.flatMap {
            !$0.isSample && PhoneCacheAccess.accepts($0, defaults: defaults, at: ReadingCache.defaultURL) ? $0 : nil
        }
        let ownID = defaults.string(forKey: "relaySourceID")
        async let relayRead = readRelay(previous: previous, now: now)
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
        var histories = contents?.histories ?? [:]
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
        cache.cloudReadAt = (contents != nil && relayResult.isComplete) || signedOut ? now : previous?.cloudReadAt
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

    private struct RelayResult: Sendable {
        var contents: CloudRelay.Contents?
        var signedOut = false
        var isComplete = true
        var retryAt: Date? = nil
        var membershipAt: Date? = nil
        var removed: [String: Date]? = nil
    }

    private enum DirectAttempt: Sendable {
        case ok(CloudRelay.Contents)
        case timedOut
        case failed(any Error)
    }

    private static func readRelay(previous: ReadingCache?, now: Date) async -> RelayResult {
        guard let container = RelayAvailability.containerIdentifier else { return RelayResult() }
        let snapshot = previous?.relaySnapshot
        let names = RelaySourceRefresh.names(in: snapshot)
        let histories = previous?.historiesBySource ?? [:]
        return await TimeLimit.run(readBudget, otherwise: RelayResult(retryAt: .now)) {
            let relay = CloudRelay.shared(containerIdentifier: container)
            do {
                let status = try await relay.accountStatus()
                if status == .noAccount { return RelayResult(signedOut: true) }
                guard status == .available else { return RelayResult(retryAt: .now) }
                guard let snapshot, !names.isEmpty else {
                    return RelayResult(contents: try await relay.contents(known: names, includePreferences: false))
                }
                let hedge = Task<CloudRelay.SourceRead?, Never> {
                    do { try await Task.sleep(for: .seconds(RelayReadings.hedgeDelay)) }
                    catch { return nil }
                    guard !Task.isCancelled else { return nil }
                    return try? await relay.sources(named: names)
                }
                let attempt = await TimeLimit.run(completeShare, otherwise: DirectAttempt.timedOut) {
                    do { return .ok(try await relay.contents(known: names, includePreferences: false)) }
                    catch { return .failed(error) }
                }
                switch attempt {
                case .ok(let complete):
                    hedge.cancel()
                    return RelayResult(contents: complete)
                case .failed(let error) where !CloudRelay.allowsSourcesFallback(after: error):
                    hedge.cancel()
                    throw error
                case .timedOut, .failed:
                    let read: CloudRelay.SourceRead
                    if case .timedOut = attempt, let hedged = await hedge.value {
                        read = hedged
                    } else {
                        hedge.cancel()
                        read = try await relay.sources(named: names)
                    }
                    guard !read.isEmpty else { return RelayResult(retryAt: .now) }
                    return RelayResult(contents: RelaySourceRefresh.contents(from: snapshot, histories: histories, read: read, now: now),
                                       isComplete: read.isComplete, retryAt: read.isComplete ? nil : .now,
                                       membershipAt: snapshot.checkedAt,
                                       removed: RelaySourceRefresh.removals(of: snapshot, after: read, now: now))
                }
            }
            catch let error as CKError where error.code == .notAuthenticated { return RelayResult(signedOut: true) }
            catch {
                let wait = (error as? CKError)?.retryAfterSeconds ?? 0
                return RelayResult(retryAt: Date.now.addingTimeInterval(wait))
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
