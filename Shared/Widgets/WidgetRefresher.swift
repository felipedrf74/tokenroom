import CloudKit
import Foundation
import Synchronization

/// Readings for widgets: the app's cache, refreshed here when it's old, within a few seconds.
/// Reads the relay and this iPhone's keys like the app does, but never writes to iCloud.
enum WidgetRefresher {
    /// A cache older than this is refreshed before a timeline is built.
    static let maxAge: TimeInterval = 15 * 60
    /// The most time a widget spends fetching.
    static let budget: TimeInterval = 6
    /// iCloud and each key provider get a second under the widget's own limit, so a slow one
    /// doesn't cost the rest and there's time to put what came back together.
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
        // A cache saved minutes ago still waits for a read when a live reading in it is about to
        // go stale: the reload asked for then (`WidgetSchedule`) is for that.
        if !force, let cached, !cached.needsWidgetRefresh(at: now, maxAge: maxAge) {
            return WidgetRefreshResult(cache: cached)
        }
        // Widgets whose timelines are due together share one refresh, rather than each reading
        // iCloud and calling every key provider.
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
        let cache = refreshed.cache.flatMap { PhoneCacheAccess.accepts($0, defaults: AppGroup.defaults) ? $0 : nil }
            ?? PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults)?
                .applyingLocalBudgetReferences(in: AppGroup.defaults)
        return WidgetRefreshResult(cache: cache, retryAt: refreshed.retryAt)
    }

    /// The refresh under way in this process.
    private static let running = Mutex<Task<WidgetRefreshResult, Never>?>(nil)

    /// Saves what it read for the app and the other widgets.
    static func refresh(previous: ReadingCache?, now: Date) async -> WidgetRefreshResult {
        let defaults = AppGroup.defaults
        var generation = PhoneCacheAccess.generation(in: defaults)
        // A refresh can start after the account changed but hold a cache captured before it.
        // Never stamp that previous account's data with the new generation.
        let previous = previous.flatMap {
            !$0.isSample && PhoneCacheAccess.accepts($0, defaults: defaults) ? $0 : nil
        }
        let ownID = defaults.string(forKey: "relaySourceID")
        async let relayRead = readRelay(previous: previous, now: now)
        async let keyRead = readKeys(defaults: defaults, now: now)
        let (relayResult, (fresh, readings, failures)) = await (relayRead, keyRead)
        guard generation == PhoneCacheAccess.generation(in: defaults) else { return WidgetRefreshResult(cache: nil) }
        let contents = relayResult.contents
        let signedOut = relayResult.signedOut
        if signedOut {
            PhoneCacheAccess.invalidate(in: defaults)
            generation = PhoneCacheAccess.generation(in: defaults)
        }
        let retryAt = WidgetRefreshResult.retryDate(cloudRetryAt: relayResult.retryAt,
                                                   keyFailures: Array(failures.values), now: now)
        guard contents != nil || !fresh.isEmpty || signedOut || (previous != nil && !failures.isEmpty) else {
            return WidgetRefreshResult(cache: nil, retryAt: retryAt)
        }
        // For the week's history: the app records these the next time it refreshes.
        HistoryStore.queue(readings, in: AppGroup.containerURL)

        // This iPhone's providers: what was just read, else the newer of its last relayed and
        // cached readings.
        let ownRecord = contents?.sources.first { $0.id == ownID }?.envelope
        let previousOwn = previous?.localSource?.envelope.providers
            ?? previous?.items.filter { $0.source == localLabel }.map(\.provider) ?? []
        // As in the app: only providers that still have a key or a plan session, and readings
        // up to a week old. Widgets don't read sessions; the app's readings of them stand in.
        // One dated ahead of the clock (saved before it was set back) is never the newer one.
        // A plan the iPhone no longer signs in to (Claude) isn't its own, whatever an older app
        // version saved.
        let listed = [
            defaults.array(forKey: "keyedProviders") as? [String],
            (defaults.array(forKey: "sessionProviders") as? [String])?.filter { Provider(rawValue: $0).map(PhoneConnect.productionAllowlist.contains) ?? false },
        ].compactMap(\.self)
        let keyed = listed.isEmpty ? nil : Set(listed.joined())
        var own = fresh
        let order = { (provider: RelayProvider) in Self.readingTime(provider).map { ReadingFreshness.ownOrdering($0, now: now) } ?? .distantPast }
        for provider in (ownRecord?.providers ?? []) + previousOwn where !fresh.contains(where: { $0.id == provider.id }) {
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
            // iCloud didn't answer in time: the other devices' readings from last time stay,
            // rather than leaving only this iPhone's.
            for carried in previous.carriedSources(excluding: localLabel) {
                sources.append(carried.source)
                histories[carried.source.id] = carried.history
            }
        }
        let localSource = ownID.map { id in
            RelayMerge.Source(id: id, label: localLabel,
                envelope: RelayEnvelope(producer: "iphone", appVersion: TokenroomIdentity.version, checkedAt: now, providers: own),
                kind: .thisPhone)
        }
        if let localSource, !own.isEmpty {
            sources.append(localSource)
            let ownID = localSource.id
            histories[ownID] = RelayHistory(series: HistoryStore.loadWithPending(from: AppGroup.containerURL, now: now))
        }
        let output = ReadingAssembler.assemble(sources: sources, histories: histories, now: now)
        var cache = ReadingCache(savedAt: now, isSample: false, items: output.connected)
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

    /// Nil without iCloud, or when it doesn't answer within its share of the widget's seconds;
    /// `refresh` then keeps the other devices' last readings beside this iPhone's fresh ones.
    private struct RelayResult: Sendable {
        var contents: CloudRelay.Contents?
        var signedOut = false
        var isComplete = true
        var retryAt: Date? = nil
        var membershipAt: Date? = nil
        var removed: [String: Date]? = nil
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
                    return RelayResult(contents: try await relay.contents(known: names))
                }
                async let byName: Result<CloudRelay.SourceRead, any Error> = {
                    do { return .success(try await relay.sources(named: names)) } catch { return .failure(error) }
                }()
                if let complete = await TimeLimit.run(completeShare, otherwise: Optional<CloudRelay.Contents>.none, {
                    try? await relay.contents(known: names)
                }) {
                    return RelayResult(contents: complete)
                }
                let read = try await byName.get()
                guard !read.isEmpty else { return RelayResult(retryAt: .now) }
                return RelayResult(contents: RelaySourceRefresh.contents(from: snapshot, histories: histories, read: read, now: now),
                                   isComplete: read.isComplete, retryAt: read.isComplete ? nil : .now,
                                   membershipAt: snapshot.checkedAt,
                                   removed: RelaySourceRefresh.removals(of: snapshot, after: read, now: now))
            }
            catch let error as CKError where error.code == .notAuthenticated { return RelayResult(signedOut: true) }
            catch {
                let wait = (error as? CKError)?.retryAfterSeconds ?? 0
                return RelayResult(retryAt: Date.now.addingTimeInterval(wait))
            }
        }
    }

    /// Providers read with this iPhone's keys, and the readings themselves (with budgets) for
    /// history. Failed attempts downgrade their retained reading; providers resting between
    /// calls (spacing, a 429) retain their previous measurement and state.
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
