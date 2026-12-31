import Foundation

private func fetchBatch<Answer: Sendable>(
    _ names: [String],
    using fetch: @Sendable ([String]) async throws -> [String: Answer]
) async throws -> [String: Answer] {
    guard !names.isEmpty else { return [:] }
    try Task.checkCancellation()
    return try await fetch(names)
}

enum RelayDirectRead {
    struct Incomplete: Error, Equatable {}

    struct QueryRefused: Error {
        var isLasting: Bool
    }

    struct ZoneMissing: Error {}

    static func records<Record: Sendable>(
        known: Set<String>,
        companions: @escaping @Sendable (String) -> [String],
        always: [String],
        discover: @escaping @Sendable () async throws -> Set<String>,
        fetch: @escaping @Sendable ([String]) async throws -> [String: Result<Record?, any Error>]
    ) async throws -> [Record] {
        let first = known.sorted()
        let initial = first + first.flatMap(companions) + always
        async let discovering = discover()
        async let fetching = fetchBatch(initial, using: fetch)
        let discovered = try await discovering
        let added = discovered.subtracting(known).sorted()
        var answers: [String: Result<Record?, any Error>]
        if added.isEmpty {
            answers = try await fetching
        } else {
            async let additional = fetchBatch(added + added.flatMap(companions), using: fetch)
            answers = try await fetching
            answers.merge(try await additional) { _, later in later }
        }
        var records: [Record] = []
        var taken: Set<String> = []
        for name in first + added + (first + added).flatMap(companions) + always where taken.insert(name).inserted {
            guard let answer = answers[name] else { throw Incomplete() }
            if let record = try answer.get() { records.append(record) }
        }
        return records
    }
}

struct RelayChangeTagCache<Value: Sendable>: Sendable {
    struct Entry: Sendable {
        var changeTag: String
        var value: Value
    }

    private(set) var epoch: UUID?
    private(set) var entries: [String: Entry] = [:]

    mutating func invalidate() {
        epoch = nil
        entries = [:]
    }

    mutating func syncEpoch(_ current: UUID) {
        if epoch != current {
            epoch = current
            entries = [:]
        }
    }

    func snapshot(for current: UUID) -> [String: Entry] {
        epoch == current ? entries : [:]
    }

    mutating func store(_ value: Value, changeTag: String?, for name: String, epoch current: UUID) {
        syncEpoch(current)
        if let changeTag, !changeTag.isEmpty {
            entries[name] = Entry(changeTag: changeTag, value: value)
        } else {
            entries[name] = nil
        }
    }

    mutating func remove(_ name: String, epoch current: UUID) {
        guard epoch == current else { return }
        entries[name] = nil
    }

    mutating func keepOnly(_ names: Set<String>, epoch current: UUID) {
        guard epoch == current else { return }
        entries = entries.filter { names.contains($0.key) }
    }
}

enum RelayConditionalFetch {
    struct Metadata: Sendable, Equatable {
        var changeTag: String?
        var matchesType: Bool
    }

    enum Fetched<Value: Sendable>: Sendable {
        case value(Value, changeTag: String?)
        case missing
    }

    enum Resolution<Value: Sendable>: Sendable {
        case cached(Value, changeTag: String)
        case fetched(Value, changeTag: String?)
        case missing
    }

    static func resolve<Value: Sendable>(
        names: [String],
        cached: [String: RelayChangeTagCache<Value>.Entry],
        fetchMetadata: @escaping @Sendable ([String]) async throws -> [String: Result<Metadata?, any Error>],
        fetchFull: @escaping @Sendable ([String]) async throws -> [String: Result<Fetched<Value>, any Error>]
    ) async throws -> [String: Result<Resolution<Value>, any Error>] {
        guard !names.isEmpty else { return [:] }
        let cachedNames = names.filter { cached[$0] != nil }
        let uncachedNames = names.filter { cached[$0] == nil }

        async let metaResults: [String: Result<Metadata?, any Error>] =
            cachedNames.isEmpty ? [:] : try await fetchMetadata(cachedNames)
        async let initialFullResults = fetchBatch(uncachedNames, using: fetchFull)

        let metadata = try await metaResults
        var answers: [String: Result<Resolution<Value>, any Error>] = [:]
        var changedNames: [String] = []

        for name in cachedNames {
            guard let result = metadata[name] else {
                changedNames.append(name)
                continue
            }
            switch result {
            case .failure(let error):
                answers[name] = .failure(error)
            case .success(nil):
                answers[name] = .success(.missing)
            case .success(let meta?):
                if !meta.matchesType {
                    answers[name] = .success(.missing)
                } else if let tag = meta.changeTag, !tag.isEmpty, let hit = cached[name], hit.changeTag == tag {
                    answers[name] = .success(.cached(hit.value, changeTag: tag))
                } else {
                    changedNames.append(name)
                }
            }
        }

        var full: [String: Result<Fetched<Value>, any Error>]
        if changedNames.isEmpty {
            full = try await initialFullResults
        } else if uncachedNames.isEmpty {
            full = try await fetchBatch(changedNames, using: fetchFull)
        } else {
            async let refreshed = fetchBatch(changedNames, using: fetchFull)
            full = try await initialFullResults
            full.merge(try await refreshed) { _, later in later }
        }
        for (name, result) in full {
            answers[name] = result.map { fetched in
                switch fetched {
                case .value(let value, let tag): .fetched(value, changeTag: tag)
                case .missing: .missing
                }
            }
        }

        return answers
    }
}
