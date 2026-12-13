import Foundation

struct PhoneCredentials: Equatable, Codable, Sendable {
    var revisions: [String: UUID] = [:]
    var pending: Set<String> = []

    static func load(at cacheURL: URL?) throws -> PhoneCredentials {
        guard let cacheURL else { return Self() }
        do {
            let data = try Data(contentsOf: cacheURL.appendingPathExtension("credentials"))
            let state = try JSONDecoder().decode(Self.self, from: data)
            guard state.pending.isSubset(of: state.revisions.keys) else { throw CocoaError(.fileReadCorruptFile) }
            return state
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Self()
        }
    }

    static func recover(at cacheURL: URL?) throws -> PhoneCredentials {
        let current = try load(at: cacheURL)
        guard !current.pending.isEmpty else { return current }
        return try current.rotate(current.pending, pending: [], at: cacheURL)
    }

    func begin(_ providers: Set<Provider>, at cacheURL: URL?) throws -> PhoneCredentials {
        guard pending.isEmpty else { throw CacheFileLock.Busy() }
        let ids = Set(providers.map(\.id))
        return try rotate(ids, pending: ids, at: cacheURL)
    }

    func finish(_ providers: Set<Provider>, at cacheURL: URL?, restoring previous: PhoneCredentials? = nil) throws -> PhoneCredentials {
        guard pending == Set(providers.map(\.id)), previous?.pending.isEmpty != false else { throw CacheFileLock.Busy() }
        return try rotate(pending, pending: [], at: cacheURL, restoring: previous)
    }

    private func rotate(_ ids: Set<String>, pending: Set<String>, at cacheURL: URL?,
                        restoring previous: PhoneCredentials? = nil) throws -> PhoneCredentials {
        var next = self
        next.pending = pending
        for id in ids {
            if let previous {
                next.revisions[id] = previous.revisions[id]
            } else {
                next.revisions[id] = UUID()
            }
        }
        guard let cacheURL else { return next }
        return try CacheFileLock.withLock(beside: cacheURL, wait: 0) {
            guard try Self.load(at: cacheURL) == self else { throw CacheFileLock.Busy() }
            try JSONEncoder().encode(next).write(to: cacheURL.appendingPathExtension("credentials"),
                                                  options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return next
        }
    }

    func permitsEcho(_ id: String) -> Bool {
        revisions[id] == nil && !pending.contains(id)
    }

    func filtered(_ cache: ReadingCache, sourceID: String?) -> ReadingCache {
        let stamps = cache.credentialRevisions ?? [:]
        guard !revisions.isEmpty || !stamps.isEmpty || !pending.isEmpty else { return cache }
        func current(_ id: String) -> Bool {
            !pending.contains(id) && stamps[id] == revisions[id]
        }
        var ownIDs = Set([sourceID, cache.localSource?.id].compactMap { $0 })
        for item in cache.items where item.resolvedOrigin == .thisPhone {
            if let id = item.sourceID { ownIDs.insert(id) }
        }
        var result = cache
        result.items.removeAll { item in
            if item.resolvedOrigin == .thisPhone { return !current(item.id) }
            return item.sourceID.map(ownIDs.contains) == true && !permitsEcho(item.id)
        }
        result.localSource?.envelope.providers.removeAll { !current($0.id) }
        if var relay = result.relaySnapshot {
            for index in relay.sources.indices {
                let source = relay.sources[index]
                let origin = source.kind ?? CollectorKind(legacyLabel: source.label)
                guard ownIDs.contains(source.id) || origin == .thisPhone else { continue }
                relay.sources[index].envelope.providers.removeAll { !permitsEcho($0.id) }
            }
            result.relaySnapshot = relay
        }
        result.credentialRevisions = revisions.isEmpty ? nil : revisions
        return result
    }
}
