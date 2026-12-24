import Foundation
import Synchronization

final class GenerationCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private struct Entry: Sendable {
        var generation: UInt64
        var value: Value
        var cachedAt: Date
        var lastUsedSequence: UInt64
    }

    private struct State: Sendable {
        var entries: [Key: Entry] = [:]
        var sequence: UInt64 = 0
    }

    let limit: Int
    let ttl: TimeInterval
    private let state = Mutex(State())

    init(limit: Int, ttl: TimeInterval) {
        self.limit = limit
        self.ttl = ttl
    }

    func value(for key: Key, generation: UInt64, now: Date) -> Value? {
        entry(for: key, generation: generation, now: now)?.value
    }

    func entry(
        for key: Key,
        generation: UInt64,
        now: Date,
        where accept: (Value) -> Bool = { _ in true }
    ) -> (value: Value, cachedAt: Date)? {
        state.withLock { store in
            guard var item = store.entries[key] else { return nil }
            let age = now.timeIntervalSince(item.cachedAt)
            guard item.generation == generation,
                  age >= 0, age < ttl,
                  accept(item.value)
            else {
                store.entries.removeValue(forKey: key)
                return nil
            }
            store.sequence &+= 1
            item.lastUsedSequence = store.sequence
            store.entries[key] = item
            return (item.value, item.cachedAt)
        }
    }

    func store(
        _ value: Value,
        for key: Key,
        generation: UInt64,
        at cachedAt: Date,
        removing shouldRemove: ((Key) -> Bool)? = nil
    ) {
        state.withLock { store in
            if let shouldRemove {
                store.entries = store.entries.filter { !shouldRemove($0.key) }
            }
            store.sequence &+= 1
            store.entries[key] = Entry(
                generation: generation,
                value: value,
                cachedAt: cachedAt,
                lastUsedSequence: store.sequence
            )
            if store.entries.count > limit,
               let oldest = store.entries.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                store.entries.removeValue(forKey: oldest)
            }
        }
    }

    func remove(for key: Key) {
        state.withLock { _ = $0.entries.removeValue(forKey: key) }
    }

    func removeAll(where shouldRemove: (Key) -> Bool) {
        state.withLock { store in
            store.entries = store.entries.filter { !shouldRemove($0.key) }
        }
    }

    func removeAll() {
        state.withLock { $0.entries.removeAll() }
    }
}
