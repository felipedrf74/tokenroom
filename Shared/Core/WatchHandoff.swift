import Compression
import CryptoKit
import Foundation

enum WatchHandoff {
    static let readingsKey = "readings"
    static let connectAvailableKey = "connectAvailable"
    static let openKey = "open"
    static let openConnect = "connect"
    static let refreshKey = "refresh"
    static let compressedMagic = Data([0x54, 0x52, 0x5A, 0x31])
    static let wireFormatKey = "watchWireFormat"
    static let compactWireFormat = "trz1"
    static let maxDecompressedBytes = 2 * 1024 * 1024
    static let paceHistoryHours = 8

    enum WireFormat: Equatable, Sendable {
        case legacyJSON
        case compactZlib
    }

    static var watchCapabilitiesContext: [String: Any] {
        [wireFormatKey: compactWireFormat]
    }

    static func watchWireFormat(in receivedContext: [String: Any]) -> WireFormat {
        (receivedContext[wireFormatKey] as? String) == compactWireFormat ? .compactZlib : .legacyJSON
    }

    static func context(readings: Data, connectAvailable: Bool) -> [String: Any] {
        var context: [String: Any] = [readingsKey: readings]
        if connectAvailable {
            context[connectAvailableKey] = true
        }
        return context
    }

    static func connectAvailable(in context: [String: Any]) -> Bool {
        context[connectAvailableKey] as? Bool ?? false
    }

    static var openConnectMessage: [String: Any] {
        [openKey: openConnect]
    }

    static func asksToOpenConnect(_ message: [String: Any]) -> Bool {
        message.count == 1 && message[openKey] as? String == openConnect
    }

    static var refreshReadingsMessage: [String: Any] {
        [refreshKey: readingsKey]
    }

    static func asksToRefreshReadings(_ message: [String: Any]) -> Bool {
        message.count == 1 && message[refreshKey] as? String == readingsKey
    }

    struct Payload: Sendable {
        var cache: ReadingCache
        var connectAvailable: Bool
    }

    static func decompressedWireJSON(_ data: Data) -> Data? {
        guard data.starts(with: compressedMagic) else { return nil }
        let compressed = Data(data.dropFirst(compressedMagic.count))
        return WatchWireCompression.decompress(compressed, maxBytes: maxDecompressedBytes)
    }

    static func decodeReadings(_ data: Data) -> ReadingCache? {
        let cache: ReadingCache?
        if data.starts(with: compressedMagic) {
            guard let json = decompressedWireJSON(data),
                  let wire = try? RelayEnvelope.decoder.decode(WatchWireCache.self, from: json)
            else { return nil }
            cache = wire.readingCache()
        } else {
            cache = try? RelayEnvelope.decoder.decode(ReadingCache.self, from: data)
        }
        guard let cache, cache.v <= ReadingCache.version, !cache.isSample else { return nil }
        return cache.restoringPhoneGeneration()
    }

    static func payload(in context: [String: Any]) -> Payload? {
        guard let data = context[readingsKey] as? Data,
              let cache = decodeReadings(data) else { return nil }
        return Payload(cache: cache, connectAvailable: connectAvailable(in: context))
    }

    static func collectForReply(budget: TimeInterval, collect: @escaping @Sendable () async -> ReadingCache?) async -> ReadingCache? {
        let collection = Task { await collect() }
        return await TimeLimit.run(budget, otherwise: Optional<ReadingCache>.none) { await collection.value }
    }

    static func cacheToSend(retained: ReadingCache?, saved: ReadingCache?, accountGeneration: String? = nil) -> ReadingCache? {
        let eligible = [retained, saved].compactMap { $0 }.filter {
            !$0.isSample && $0.v <= ReadingCache.version && $0.accountGeneration == accountGeneration
        }
        guard let retained = eligible.first else { return nil }
        guard eligible.count > 1 else { return retained }
        return retained.mergingUpdate(eligible[1])
    }
}

extension WatchHandoff {
    static let payloadLimit = 48 * 1024
    static let historySteps = [0]
    static let legacyHistorySteps = [48, 24, 0]

    struct EncodedReadings: Sendable {
        var data: Data
        var historyHours: Int?
        var isOverLimit: Bool
    }

    static func encodedReadings(
        _ cache: ReadingCache,
        limit: Int = payloadLimit,
        format: WireFormat = .compactZlib
    ) -> EncodedReadings? {
        var cache = cache
        if let revisions = cache.credentialRevisions, !revisions.isEmpty, var local = cache.localSource {
            let markers = revisions.mapValues { revision in
                let digest = SHA256.hash(data: Data(revision.uuidString.utf8))
                return Data(digest.prefix(16)).base64EncodedString()
            }
            let generation = ReadingCache.PhoneGeneration(account: local.accountGeneration, providers: markers)
            guard let stamp = try? generation.encoded() else { return nil }
            local.accountGeneration = stamp
            cache.localSource = local
        }
        cache.credentialRevisions = nil
        switch format {
        case .compactZlib:
            guard let whole = encodeWire(cache, historyHours: paceHistoryHours) else { return nil }
            if whole.count <= limit { return EncodedReadings(data: whole, historyHours: nil, isOverLimit: false) }
            var last = whole
            for hours in historySteps {
                guard let data = encodeWire(cache, historyHours: hours) else { return nil }
                last = data
                if data.count <= limit { return EncodedReadings(data: data, historyHours: hours, isOverLimit: false) }
            }
            return EncodedReadings(data: last, historyHours: 0, isOverLimit: true)
        case .legacyJSON:
            guard let whole = try? RelayEnvelope.encoder.encode(cache) else { return nil }
            if whole.count <= limit { return EncodedReadings(data: whole, historyHours: nil, isOverLimit: false) }
            var last = whole
            for hours in legacyHistorySteps {
                guard let data = try? RelayEnvelope.encoder.encode(cache.trimmingHistory(toLast: hours)) else { return nil }
                last = data
                if data.count <= limit { return EncodedReadings(data: data, historyHours: hours, isOverLimit: false) }
            }
            return EncodedReadings(data: last, historyHours: 0, isOverLimit: true)
        }
    }

    private static func encodeWire(_ cache: ReadingCache, historyHours: Int) -> Data? {
        let wire = WatchWireCache(cache, historyHours: historyHours)
        guard let json = try? RelayEnvelope.encoder.encode(wire),
              let compressed = WatchWireCompression.compress(json) else { return nil }
        return compressedMagic + compressed
    }
}

extension ReadingCache {
    func trimmingHistory(toLast hours: Int) -> ReadingCache {
        var copy = self
        copy.items = items.map { item in
            var item = item
            item.history = item.history.compactMapValues { $0.trimmed(toLast: hours) }
            return item
        }
        return copy
    }
}

struct WatchHandoffDigest: Equatable, Sendable {
    let readingsHash: Data
    let byteCount: Int
    let connectAvailable: Bool

    init(readings: Data, connectAvailable: Bool) {
        self.readingsHash = Data(SHA256.hash(data: readings))
        self.byteCount = readings.count
        self.connectAvailable = connectAvailable
    }
}

struct WatchHandoffTracker: Sendable {
    private(set) var lastDelivered: WatchHandoffDigest?
    private(set) var inFlightDigest: WatchHandoffDigest?
    private(set) var activeReplyRefreshes = 0
    private(set) var hasDeferredFlush = false
    private var deliveryGeneration: UInt64 = 0

    mutating func beginReplyRefresh() {
        activeReplyRefreshes += 1
    }

    mutating func finishReplyRefresh() -> Bool {
        if activeReplyRefreshes > 0 {
            activeReplyRefreshes -= 1
        }
        guard activeReplyRefreshes == 0, inFlightDigest == nil, hasDeferredFlush else { return false }
        hasDeferredFlush = false
        return true
    }

    mutating func deferFlushIfReplyInFlight() -> Bool {
        guard activeReplyRefreshes > 0 else { return false }
        hasDeferredFlush = true
        return true
    }

    mutating func beginContextSend(_ digest: WatchHandoffDigest) -> UInt64? {
        if activeReplyRefreshes > 0 {
            hasDeferredFlush = true
            return nil
        }
        if lastDelivered == digest || inFlightDigest == digest {
            return nil
        }
        if inFlightDigest != nil {
            hasDeferredFlush = true
            return nil
        }
        inFlightDigest = digest
        return deliveryGeneration
    }

    mutating func finishContextSend(_ digest: WatchHandoffDigest, generation: UInt64, succeeded: Bool) -> Bool {
        if inFlightDigest == digest {
            inFlightDigest = nil
        }
        if succeeded, generation == deliveryGeneration {
            lastDelivered = digest
        }
        guard hasDeferredFlush, activeReplyRefreshes == 0, inFlightDigest == nil else { return false }
        hasDeferredFlush = false
        return true
    }

    mutating func resetDeliveryState() {
        deliveryGeneration &+= 1
        lastDelivered = nil
        if inFlightDigest != nil {
            hasDeferredFlush = true
        }
    }
}

struct WatchContextDecoder: Sendable {
    struct Update: Sendable {
        var cache: ReadingCache?
        var connectAvailable: Bool
    }

    private(set) var lastDigest: WatchHandoffDigest?
    private var lastReadingsHash: Data?
    private var lastReadingsByteCount: Int?

    mutating func decodeIfChanged(
        _ context: [String: Any],
        decode: (Data) -> ReadingCache? = WatchHandoff.decodeReadings
    ) -> Update? {
        guard let data = context[WatchHandoff.readingsKey] as? Data else { return nil }
        let connectAvailable = WatchHandoff.connectAvailable(in: context)
        let digest = WatchHandoffDigest(readings: data, connectAvailable: connectAvailable)
        guard digest != lastDigest else { return nil }
        if lastReadingsHash == digest.readingsHash, lastReadingsByteCount == digest.byteCount {
            lastDigest = digest
            return Update(cache: nil, connectAvailable: connectAvailable)
        }
        guard let cache = decode(data) else { return nil }
        lastDigest = digest
        lastReadingsHash = digest.readingsHash
        lastReadingsByteCount = digest.byteCount
        return Update(cache: cache, connectAvailable: connectAvailable)
    }

    mutating func reset() {
        lastDigest = nil
        lastReadingsHash = nil
        lastReadingsByteCount = nil
    }
}

enum WatchCacheWritePolicy {
    static func shouldWrite(merged: ReadingCache, persisted: ReadingCache?, needsValidation: Bool) -> Bool {
        needsValidation || merged != persisted
    }
}

private enum WatchWireCompression {
    private static let chunkSize = 16 * 1024

    static func compress(_ input: Data) -> Data? {
        process(input, operation: COMPRESSION_STREAM_ENCODE, maxOutputBytes: nil)
    }

    static func decompress(_ payload: Data, maxBytes: Int) -> Data? {
        guard !payload.isEmpty else { return nil }
        return process(payload, operation: COMPRESSION_STREAM_DECODE, maxOutputBytes: maxBytes)
    }

    private static func process(_ input: Data, operation: compression_stream_operation, maxOutputBytes: Int?) -> Data? {
        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        guard compression_stream_init(streamPointer, operation, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(streamPointer) }

        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { destination.deallocate() }

        var output = Data()
        let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)

        return input.withUnsafeBytes { rawBuffer -> Data? in
            let sourceBase = rawBuffer.bindMemory(to: UInt8.self).baseAddress
            streamPointer.pointee.src_ptr = sourceBase ?? UnsafePointer(destination)
            streamPointer.pointee.src_size = rawBuffer.count

            while true {
                let remainingBefore = streamPointer.pointee.src_size
                streamPointer.pointee.dst_ptr = destination
                streamPointer.pointee.dst_size = chunkSize
                let status = compression_stream_process(streamPointer, flags)
                let produced = chunkSize - streamPointer.pointee.dst_size
                if produced > 0 {
                    if let maxOutputBytes, output.count + produced > maxOutputBytes {
                        return nil
                    }
                    output.append(destination, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && streamPointer.pointee.src_size == remainingBefore {
                        return nil
                    }
                case COMPRESSION_STATUS_END:
                    return output
                default:
                    return nil
                }
            }
        }
    }
}

private struct WatchWireCache: Codable {
    var v: Int
    var savedAt: Date
    var isSample: Bool
    var accountGeneration: String?
    var cloudReadAt: Date?
    var providers: [RelayProvider]
    var items: [Item]
    var relaySnapshot: RelaySnapshot?
    var localSource: SourceSnapshot?
    var localSourceRef: Int?
    var localSourceAccountGeneration: String?

    struct Item: Codable {
        var provider: Int
        var source: String
        var history: [String: UsageHistory]?
        var origin: CollectorKind?
        var sourceID: String?
    }

    struct SourceSnapshot: Codable {
        var id: String
        var label: String
        var kind: CollectorKind?
        var envelope: Envelope
        var accountGeneration: String?
    }

    struct Envelope: Codable {
        var v: Int
        var minReader: Int
        var producer: String
        var appVersion: String
        var checkedAt: Date
        var providers: [Int]
        var live: RelayLive?
        var sharedXSource: String?
    }

    struct RelaySnapshot: Codable {
        var checkedAt: Date
        var sources: [SourceSnapshot]
        var removed: [String: Date]?
    }

    init(_ cache: ReadingCache, historyHours: Int) {
        var table = ProviderTable()
        self.v = cache.v
        self.savedAt = cache.savedAt
        self.isSample = cache.isSample
        self.accountGeneration = cache.accountGeneration
        self.cloudReadAt = cache.cloudReadAt
        self.items = cache.items.map { item in
            let trimmedHistory = Self.watchHistory(for: item, maxHours: historyHours)
            return Item(
                provider: table.intern(item.provider),
                source: item.source,
                history: trimmedHistory.isEmpty ? nil : trimmedHistory,
                origin: item.origin,
                sourceID: item.sourceID
            )
        }
        if let relay = cache.relaySnapshot {
            let sources = relay.sources.map { Self.encodeSource($0, table: &table) }
            self.relaySnapshot = RelaySnapshot(checkedAt: relay.checkedAt, sources: sources, removed: relay.removed)
            if let local = cache.localSource,
               let matchIndex = relay.sources.firstIndex(where: { Self.canReference(local: local, as: $0) }) {
                self.localSource = nil
                self.localSourceRef = matchIndex
                let matched = relay.sources[matchIndex]
                self.localSourceAccountGeneration = local.accountGeneration != matched.accountGeneration ? local.accountGeneration : nil
            } else {
                self.localSource = cache.localSource.map { Self.encodeSource($0, table: &table) }
                self.localSourceRef = nil
                self.localSourceAccountGeneration = nil
            }
        } else {
            self.relaySnapshot = nil
            self.localSource = cache.localSource.map { Self.encodeSource($0, table: &table) }
            self.localSourceRef = nil
            self.localSourceAccountGeneration = nil
        }
        self.providers = table.providers
    }

    func readingCache() -> ReadingCache? {
        var decodedItems: [ReadingCache.Item] = []
        decodedItems.reserveCapacity(items.count)
        for item in items {
            guard providers.indices.contains(item.provider) else { return nil }
            decodedItems.append(ReadingCache.Item(
                provider: providers[item.provider],
                source: item.source,
                history: item.history ?? [:],
                origin: item.origin,
                sourceID: item.sourceID
            ))
        }

        var decodedRelay: ReadingCache.RelaySnapshot?
        if let relaySnapshot {
            var decodedSources: [ReadingCache.SourceSnapshot] = []
            decodedSources.reserveCapacity(relaySnapshot.sources.count)
            for source in relaySnapshot.sources {
                guard let decoded = decodeSource(source) else { return nil }
                decodedSources.append(decoded)
            }
            decodedRelay = ReadingCache.RelaySnapshot(
                checkedAt: relaySnapshot.checkedAt,
                sources: decodedSources,
                removed: relaySnapshot.removed
            )
        }

        let decodedLocal: ReadingCache.SourceSnapshot?
        if let localSourceRef {
            guard let sources = decodedRelay?.sources, sources.indices.contains(localSourceRef) else { return nil }
            var matched = sources[localSourceRef]
            if let localSourceAccountGeneration {
                matched.accountGeneration = localSourceAccountGeneration
            }
            decodedLocal = matched
        } else if let localSource {
            guard let decoded = decodeSource(localSource) else { return nil }
            decodedLocal = decoded
        } else {
            decodedLocal = nil
        }

        return ReadingCache(
            v: v,
            savedAt: savedAt,
            isSample: isSample,
            items: decodedItems,
            accountGeneration: accountGeneration,
            relaySnapshot: decodedRelay,
            localSource: decodedLocal,
            cloudReadAt: cloudReadAt
        )
    }

    private func decodeSource(_ source: SourceSnapshot) -> ReadingCache.SourceSnapshot? {
        var envelopeProviders: [RelayProvider] = []
        envelopeProviders.reserveCapacity(source.envelope.providers.count)
        for index in source.envelope.providers {
            guard providers.indices.contains(index) else { return nil }
            envelopeProviders.append(providers[index])
        }
        let envelope = RelayEnvelope(
            v: source.envelope.v,
            minReader: source.envelope.minReader,
            producer: source.envelope.producer,
            appVersion: source.envelope.appVersion,
            checkedAt: source.envelope.checkedAt,
            providers: envelopeProviders,
            live: source.envelope.live,
            sharedXSource: source.envelope.sharedXSource
        )
        var snapshot = ReadingCache.SourceSnapshot(RelayMerge.Source(
            id: source.id,
            label: source.label,
            envelope: envelope,
            kind: source.kind
        ))
        snapshot.accountGeneration = source.accountGeneration
        return snapshot
    }

    private static func encodeSource(_ source: ReadingCache.SourceSnapshot, table: inout ProviderTable) -> SourceSnapshot {
        SourceSnapshot(
            id: source.id,
            label: source.label,
            kind: source.kind,
            envelope: Envelope(
                v: source.envelope.v,
                minReader: source.envelope.minReader,
                producer: source.envelope.producer,
                appVersion: source.envelope.appVersion,
                checkedAt: source.envelope.checkedAt,
                providers: source.envelope.providers.map { table.intern($0) },
                live: source.envelope.live,
                sharedXSource: source.envelope.sharedXSource
            ),
            accountGeneration: source.accountGeneration
        )
    }

    private static func canReference(local: ReadingCache.SourceSnapshot, as candidate: ReadingCache.SourceSnapshot) -> Bool {
        guard local.id == candidate.id,
              local.label == candidate.label,
              local.kind == candidate.kind,
              local.envelope == candidate.envelope else { return false }
        return local.accountGeneration == candidate.accountGeneration || candidate.accountGeneration == nil
    }

    private static func watchHistory(for item: ReadingCache.Item, maxHours: Int) -> [String: UsageHistory] {
        guard maxHours > 0, !item.history.isEmpty else { return [:] }
        var result: [String: UsageHistory] = [:]
        for window in item.provider.windows where window.isMetered && window.pace == nil {
            guard let week = item.history[window.id],
                  let trimmed = trimForWatchPace(week, maxHours: maxHours) else { continue }
            result[window.id] = trimmed
        }
        return result
    }

    private static func trimForWatchPace(_ week: UsageHistory, maxHours: Int) -> UsageHistory? {
        guard maxHours > 0, let lastNonNil = week.used.lastIndex(where: { $0 != nil }) else { return nil }
        let windowStart = max(0, lastNonNil - maxHours + 1)
        guard let firstNonNil = week.used[windowStart...lastNonNil].firstIndex(where: { $0 != nil }) else { return nil }
        var copy = week
        copy.start = week.start.addingTimeInterval(Double(firstNonNil) * UsageHistory.step)
        copy.used = Array(week.used[firstNonNil...lastNonNil])
        copy.amounts = nil
        copy.amountUnit = nil
        copy.amountCheckedAt = nil
        copy.resets = nil
        copy.windowResetsAt = nil
        return copy
    }

    private struct ProviderTable {
        var providers: [RelayProvider] = []
        private var indicesByID: [String: [Int]] = [:]

        mutating func intern(_ provider: RelayProvider) -> Int {
            if let existing = indicesByID[provider.id]?.first(where: { providers[$0] == provider }) {
                return existing
            }
            let index = providers.count
            providers.append(provider)
            indicesByID[provider.id, default: []].append(index)
            return index
        }
    }
}

enum WatchHandoffSchedule {
    static let checkStep: TimeInterval = 30 * 60

    static func checks(in cache: ReadingCache) -> [String: Date] {
        Dictionary(cache.items.compactMap { item in
            (item.provider.checkedAt ?? item.provider.fetchedAt).map { (item.id, $0) }
        }, uniquingKeysWith: { first, second in max(first, second) })
    }

    static func checksMoved(_ checks: [String: Date], since handedOver: [String: Date]) -> Bool {
        checks.contains { id, checked in
            handedOver[id].map { checked.timeIntervalSince($0) >= checkStep } ?? false
        }
    }
}

struct WatchRefreshGate {
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    private var requestedAgain = false
    private var requestedForeground = false

    mutating func begin(force: Bool, background: Bool = false, now: Date) -> Bool {
        if !force, let lastRefresh, (0..<60).contains(now.timeIntervalSince(lastRefresh)) { return false }
        guard !isRefreshing else {
            requestedAgain = true
            if !background { requestedForeground = true }
            return false
        }
        isRefreshing = true
        lastRefresh = now
        return true
    }

    mutating func finish() -> Bool {
        finishWithMode().shouldRetry
    }

    mutating func finishWithMode() -> (shouldRetry: Bool, background: Bool) {
        let retry = requestedAgain
        let nextBackground = !requestedForeground
        isRefreshing = false
        requestedAgain = false
        requestedForeground = false
        return (retry, nextBackground)
    }

    mutating func accountChanged() {
        lastRefresh = nil
    }
}
