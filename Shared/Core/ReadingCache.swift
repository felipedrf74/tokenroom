import Foundation

struct ReadingCache: Codable, Equatable, Sendable {
    static let version = 1
    static let fileName = "readings.json"

    struct Item: Codable, Equatable, Sendable, Identifiable {
        var provider: RelayProvider
        var source: String
        var history: [String: UsageHistory] = [:]
        var origin: CollectorKind? = nil
        var sourceID: String? = nil

        var id: String { provider.id }

        func attention(now: Date) -> String? {
            ReadingText.attention(provider, now: now, lead: provider.leadWindow(now: now, history: history))
        }

        var resolvedOrigin: CollectorKind {
            origin ?? CollectorKind(legacyLabel: source)
        }
    }

    var v: Int = ReadingCache.version
    var savedAt: Date
    var isSample: Bool
    var items: [Item]
    var accountGeneration: String? = nil
    var relaySnapshot: RelaySnapshot? = nil
    var localSource: SourceSnapshot? = nil
    var cloudReadAt: Date? = nil
    var credentialRevisions: [String: UUID]? = nil
    var historyReadAt: Date? = nil

    func needsWidgetRefresh(at now: Date, maxAge: TimeInterval, includeHistory: Bool = false) -> Bool {
        guard let cloudReadAt, (0..<maxAge).contains(now.timeIntervalSince(cloudReadAt)) else { return true }
        if includeHistory {
            guard let historyReadAt, (0..<maxAge).contains(now.timeIntervalSince(historyReadAt)) else { return true }
        }
        return nearsStale(at: now)
    }

    struct SourceSnapshot: Codable, Equatable, Sendable {
        var id: String
        var label: String
        var kind: CollectorKind?
        var envelope: RelayEnvelope
        var accountGeneration: String? = nil
        var providerGenerations: [String: String]? = nil

        init(_ source: RelayMerge.Source) {
            id = source.id
            label = source.label
            kind = source.kind
            envelope = source.envelope
        }

        var source: RelayMerge.Source {
            .init(id: id, label: label, envelope: envelope, kind: kind)
        }
    }

    struct PhoneGeneration: Codable {
        static let prefix = "phone-v1:"
        let account: String?
        let providers: [String: String]

        func encoded() throws -> String {
            Self.prefix + String(decoding: try RelayEnvelope.encoder.encode(self), as: UTF8.self)
        }
    }

    func restoringPhoneGeneration() -> Self {
        guard var local = localSource, let value = local.accountGeneration,
              value.hasPrefix(PhoneGeneration.prefix),
              let stamp = try? RelayEnvelope.decoder.decode(PhoneGeneration.self, from: Data(value.utf8.dropFirst(PhoneGeneration.prefix.utf8.count)))
        else { return self }
        var copy = self
        local.accountGeneration = stamp.account
        local.providerGenerations = stamp.providers
        copy.localSource = local
        return copy
    }

    struct RelaySnapshot: Codable, Equatable, Sendable {
        var checkedAt: Date
        var sources: [SourceSnapshot]
        var removed: [String: Date]? = nil

        func removals(after date: Date, now: Date) -> [String: Date] {
            (removed ?? [:]).filter { ReadingFreshness.ordering($0.value, now: now) > ReadingFreshness.ordering(date, now: now) }
        }
    }

    func reconcilingSourceUpdate(_ incoming: ReadingCache, now: Date = .now) -> ReadingCache? {
        let order = { (date: Date) in ReadingFreshness.ordering(date, now: now) }
        let incomingIsNewer = order(incoming.savedAt) >= order(savedAt)
        guard relaySnapshot != nil || localSource != nil,
              incoming.relaySnapshot != nil || incoming.localSource != nil else { return nil }

        var result = incomingIsNewer ? incoming : self
        var local: SourceSnapshot?
        switch (localSource, incoming.localSource) {
        case (nil, var candidate):
            if candidate != nil { result.credentialRevisions = incoming.credentialRevisions }
            let generation = candidate?.accountGeneration ?? incoming.accountGeneration
            candidate?.accountGeneration = generation
            local = candidate
        case (var retained, nil):
            result.credentialRevisions = credentialRevisions
            let generation = retained?.accountGeneration ?? accountGeneration
            retained?.accountGeneration = generation
            local = retained
        case (let retained?, let candidate?):
            let retainedGeneration = retained.accountGeneration ?? accountGeneration
            let candidateGeneration = candidate.accountGeneration ?? incoming.accountGeneration
            if retained.id != candidate.id || retainedGeneration != candidateGeneration {
                return result
            }
            let candidateTime = order(candidate.envelope.checkedAt)
            let retainedTime = order(retained.envelope.checkedAt)
            let candidateWins = candidateTime == retainedTime ? incomingIsNewer : candidateTime > retainedTime
            result.credentialRevisions = candidateWins ? incoming.credentialRevisions : credentialRevisions
            var newer = candidateWins ? candidate : retained
            let older = candidateWins ? retained : candidate
            let time = { (provider: RelayProvider) in provider.checkedAt ?? provider.fetchedAt }
            newer.envelope.providers = newer.envelope.providers.map { provider in
                guard retained.providerGenerations?[provider.id] == candidate.providerGenerations?[provider.id],
                      credentialRevisions?[provider.id] == incoming.credentialRevisions?[provider.id],
                      !ReadingFreshness.explicitStates.contains(provider.state),
                      let kept = older.envelope.providers.first(where: { $0.id == provider.id }), let keptTime = time(kept),
                      !ReadingFreshness.isFuture(keptTime, now: now),
                      order(keptTime) > order(time(provider) ?? .distantPast) else { return provider }
                return kept
            }
            local = newer
            local?.accountGeneration = candidateGeneration
        }

        let relay: RelaySnapshot?
        var other: RelaySnapshot?
        switch (relaySnapshot, incoming.relaySnapshot) {
        case (nil, let candidate): relay = candidate
        case (let retained, nil): relay = retained
        case (let retained?, let candidate?):
            let candidateWins = order(candidate.checkedAt) >= order(retained.checkedAt)
            relay = candidateWins ? candidate : retained
            other = candidateWins ? retained : candidate
        }
        if let local, !local.envelope.isReadable { return nil }

        var sources = Dictionary((relay?.sources ?? []).filter { $0.envelope.isReadable }.map { ($0.id, $0) },
                                 uniquingKeysWith: { first, second in
            order(second.envelope.checkedAt) > order(first.envelope.checkedAt) ? second : first
        })
        for candidate in other?.sources ?? [] where candidate.envelope.isReadable {
            guard let kept = sources[candidate.id], order(candidate.envelope.checkedAt) > order(kept.envelope.checkedAt) else { continue }
            sources[candidate.id] = candidate
        }
        if let relay {
            var removed = relay.removals(after: relay.checkedAt, now: now)
            for (id, date) in other?.removals(after: relay.checkedAt, now: now) ?? [:] where removed[id].map({ order(date) > order($0) }) ?? true {
                removed[id] = date
            }
            if let local { removed[local.id] = nil }
            for id in removed.keys { sources[id] = nil }
            result.savedAt = max(result.savedAt, relay.checkedAt)
            result.relaySnapshot = RelaySnapshot(checkedAt: relay.checkedAt, sources: relay.sources.compactMap { source in
                source.id == local?.id ? source : removed[source.id] == nil ? sources[source.id] ?? source : nil
            }, removed: removed.isEmpty ? nil : removed)
        }
        if var paired = local {
            if let published = sources[paired.id], order(published.envelope.checkedAt) > order(paired.envelope.checkedAt) {
                let generations = paired.providerGenerations
                let directOnly = { (id: String) in result.credentialRevisions?[id] != nil || generations?[id] != nil }
                let direct = paired.envelope.providers.filter { directOnly($0.id) }
                let checked = paired.envelope.checkedAt
                paired.envelope = published.envelope
                if generations != nil { paired.envelope.checkedAt = checked }
                paired.envelope.providers.removeAll { directOnly($0.id) }
                paired.envelope.providers += direct
            }
            sources[paired.id] = paired
            local = paired
        }

        var histories: [String: RelayHistory] = [:]
        var historyChecks: [String: Date] = [:]
        for cache in [self, incoming] {
            for item in cache.items {
                guard let sourceID = item.sourceID, sources[sourceID] != nil, !item.history.isEmpty,
                      sourceID != local?.id || (cache.credentialRevisions?[item.id] == result.credentialRevisions?[item.id]
                          && cache.localSource?.providerGenerations?[item.id] == local?.providerGenerations?[item.id])
                else { continue }
                let key = RelayHistory.key(provider: sourceID, window: item.id)
                let itemChecked = item.provider.checkedAt ?? item.provider.fetchedAt ?? cache.savedAt
                let checked = sourceID == local?.id
                    ? itemChecked
                    : (cache.historyReadAt.map(order) ?? order(itemChecked))
                guard historyChecks[key].map({ checked >= $0 }) != false else { continue }
                historyChecks[key] = checked
                for (window, week) in item.history {
                    histories[sourceID, default: RelayHistory(series: [:])].series[RelayHistory.key(provider: item.id, window: window)] = week
                }
            }
        }

        result.localSource = local
        var carried: [String: Item] = [:]
        if relay == nil, let local {
            let older = incomingIsNewer ? self : incoming
            let remote = { (item: Item) in item.sourceID != local.id && item.resolvedOrigin != .thisPhone }
            result.items = result.mergingItems(from: older, now: now, including: remote)
            for item in result.items { carried[item.id] = item }
            for copy in result.carriedSources(excluding: local.label) {
                sources[copy.source.id] = SourceSnapshot(copy.source)
                histories[copy.source.id] = copy.history
            }
        }
        let newestSource = sources.values.map { order($0.envelope.checkedAt) }.max() ?? result.savedAt
        let assembledAt = max(result.savedAt, newestSource)
        result.items = ReadingAssembler.assemble(sources: sources.values.sorted { $0.id < $1.id }.map(\.source),
                                               histories: histories, now: assembledAt).connected
        for index in result.items.indices where result.items[index].sourceID != local?.id {
            if let original = carried[result.items[index].id] {
                result.items[index].sourceID = original.sourceID
                result.items[index].origin = original.origin
            }
        }
        return result
    }

    var checkedAt: Date? {
        items.compactMap { $0.provider.checkedAt ?? $0.provider.fetchedAt }.min()
    }

    var runOuts: [String: Date] {
        RelayEnvelope(producer: "cache", appVersion: "", checkedAt: .distantPast, providers: items.map(\.provider)).runOuts
    }

    var materialHash: Int {
        var hasher = Hasher()
        hasher.combine(isSample)
        hasher.combine(items.map(\.id))
        hasher.combine(RelayEnvelope(producer: "cache", appVersion: "", checkedAt: .distantPast, providers: items.map(\.provider)).materialHash)
        return hasher.finalize()
    }

    var reloadSignature: Int {
        reloadSignature(for: items)
    }

    func materialHash(at date: Date) -> Int {
        presented(at: date).materialHash
    }

    func reloadSignature(at date: Date) -> Int {
        let aged = items.compactMap { item -> Item? in
            guard let provider = ReadingFreshness.present(item.provider, fallback: savedAt, now: date) else { return nil }
            var copy = item
            copy.provider = provider
            return copy
        }
        return reloadSignature(for: aged)
    }

    private func reloadSignature(for items: [Item]) -> Int {
        var hasher = Hasher()
        hasher.combine(isSample)
        for item in items.sorted(by: { $0.id < $1.id }) {
            hasher.combine(item.id)
            hasher.combine(item.provider.sharedXConnections)
            hasher.combine(item.provider.state)
            for window in item.provider.windows where window.isMetered {
                hasher.combine(window.id)
                hasher.combine(window.used >= 100 ? 3 : window.used >= 95 ? 2 : window.used >= 80 ? 1 : 0)
                hasher.combine(window.resetsAt.flatMap { Int(exactly: ($0.timeIntervalSince1970 / 3600).rounded()) })
            }
        }
        return hasher.finalize()
    }

    func nextReload(after now: Date, reloads: Int) -> Date {
        WidgetSchedule.nextReload(after: now, items: presented(at: now).items, reloads: reloads)
    }

    func changes(since previous: ReadingCache?, at date: Date) -> (shown: Bool, worthReload: Bool) {
        (materialHash(at: date) != previous?.materialHash(at: date),
         reloadSignature(at: date) != previous?.reloadSignature(at: date))
    }

    static var defaultURL: URL? {
        AppGroup.containerURL?.appendingPathComponent(fileName)
    }

    static func load(from url: URL) -> ReadingCache? {
        guard let data = try? Data(contentsOf: url),
              let cache = try? RelayEnvelope.decoder.decode(ReadingCache.self, from: data),
              cache.v <= version
        else { return nil }
        return cache.restoringPhoneGeneration()
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data: Data
        if let encoded = try? RelayEnvelope.encoder.encode(self) {
            data = encoded
        } else {
            data = try RelayEnvelope.encoder.encode(droppingUnencodableProviders())
        }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func droppingUnencodableProviders() -> ReadingCache {
        var copy = self
        copy.items = items.filter { (try? RelayEnvelope.encoder.encode($0)) != nil }
        if var local = copy.localSource {
            local.envelope.providers = local.envelope.providers.filter { (try? RelayEnvelope.encoder.encode($0)) != nil }
            copy.localSource = local
        }
        if var relay = copy.relaySnapshot {
            relay.sources = relay.sources.map { source in
                var sanitized = source
                sanitized.envelope.providers = source.envelope.providers.filter { (try? RelayEnvelope.encoder.encode($0)) != nil }
                return sanitized
            }
            copy.relaySnapshot = relay
        }
        return copy
    }
}

enum WidgetSchedule {
    static let busyInterval: TimeInterval = 30 * 60
    static let calmInterval: TimeInterval = 60 * 60
    static let busyUse = 80.0
    static let busyHorizon: TimeInterval = 12 * 3600
    static let busyAllowance = 32

    static func nextReload(after now: Date, items: [ReadingCache.Item], reloads: Int = 0) -> Date {
        guard reloads < busyAllowance else { return now.addingTimeInterval(calmInterval) }
        let busy = items.contains { item in
            item.provider.isLive && item.provider.windows.contains { window in
                guard window.isMetered, window.used >= busyUse, let resetsAt = window.resetsAt else { return false }
                return resetsAt > now && resetsAt.timeIntervalSince(now) <= busyHorizon
            }
        }
        let scheduled = now.addingTimeInterval(busy ? busyInterval : calmInterval)
        let boundaries = items.flatMap { item -> [Date] in
            guard let checked = item.provider.checkedAt ?? item.provider.fetchedAt else { return [] }
            let expiry = checked.addingTimeInterval(ReadingFreshness.expiresAfter + 1)
            guard item.provider.isLive else { return [expiry] }
            return [checked.addingTimeInterval(ReadingFreshness.staleAfter - ReadingFreshness.staleLead), expiry]
        }.filter { $0 > now }
        return min(scheduled, boundaries.min() ?? scheduled)
    }

    static func relevance(of provider: RelayProvider, now: Date) -> [(window: RelayWindow, span: ClosedRange<Date>)] {
        guard provider.isLive else { return [] }
        var spans: [(window: RelayWindow, span: ClosedRange<Date>)] = []
        let followed = provider.windowToFollow(now: now)
        if let followed, let resetsAt = followed.resetsAt {
            spans.append((followed, max(now, resetsAt.addingTimeInterval(-RelayProvider.followHorizon))...resetsAt))
        }
        let busiest = provider.windows.filter {
            $0.isMetered && $0.used >= busyUse && !$0.isAwaitingReading(at: now) && !provider.isIndividuallyStale($0, now: now)
        }.max { $0.used < $1.used }
        if let busiest, busiest.id != followed?.id {
            let end = min(busiest.resetsAt ?? now.addingTimeInterval(busyHorizon), now.addingTimeInterval(busyHorizon))
            if end > now {
                spans.append((busiest, now...end))
            }
        }
        return spans
    }
}
