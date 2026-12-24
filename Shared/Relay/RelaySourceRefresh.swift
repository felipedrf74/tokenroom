import Foundation
import Synchronization

enum RelayHedgedRead {
    enum Outcome: Sendable {
        case complete(CloudRelay.Contents)
        case fallback(CloudRelay.SourceRead)
        case failed(any Error)
        case timedOut
    }

    private enum DirectAttempt: Sendable {
        case ok(CloudRelay.Contents)
        case timedOut
        case failed(any Error)
    }

    private enum HedgeSlot: Sendable {
        case idle
        case started
        case cancelled
        case completed(Result<CloudRelay.SourceRead, any Error>)
    }

    private final class HedgeLock: Sendable {
        private let slot = Mutex(HedgeSlot.idle)

        func withLock<Value: Sendable>(_ change: (inout HedgeSlot) -> Value) -> Value {
            slot.withLock { change(&$0) }
        }
    }

    private enum HedgeOutcome: Sendable {
        case notStarted
        case completed(Result<CloudRelay.SourceRead, any Error>)
    }

    static func run(
        names: [String],
        budget: TimeInterval,
        share: TimeInterval,
        hedgeDelay: TimeInterval,
        contents: @escaping @Sendable ([String]) async throws -> CloudRelay.Contents,
        sources: @escaping @Sendable ([String]) async throws -> CloudRelay.SourceRead
    ) async -> Outcome {
        guard budget > 0 else { return .timedOut }
        let slot = HedgeLock()
        let outcome = await TimeLimit.run(budget, otherwise: Outcome.timedOut) {
            guard !names.isEmpty else {
                do { return .complete(try await contents(names)) }
                catch { return .failed(error) }
            }
            let effectiveShare = min(share, budget * 0.8)
            let effectiveHedgeDelay = min(hedgeDelay, effectiveShare * 0.5)
            let hedge = Task<HedgeOutcome, Never> {
                if effectiveHedgeDelay > 0 {
                    do { try await Task.sleep(for: .seconds(effectiveHedgeDelay)) }
                    catch { return .notStarted }
                }
                let claimed = slot.withLock { state -> Bool in
                    guard case .idle = state, !Task.isCancelled else { return false }
                    state = .started
                    return true
                }
                guard claimed else { return .notStarted }
                let result: Result<CloudRelay.SourceRead, any Error>
                do { result = .success(try await sources(names)) }
                catch { result = .failure(error) }
                slot.withLock { state in
                    if case .started = state {
                        state = .completed(result)
                    }
                }
                return .completed(result)
            }
            defer {
                slot.withLock { state in
                    if case .idle = state { state = .cancelled }
                }
                hedge.cancel()
            }
            let attempt = await TimeLimit.run(effectiveShare, otherwise: DirectAttempt.timedOut) {
                do { return .ok(try await contents(names)) }
                catch { return .failed(error) }
            }
            switch attempt {
            case .ok(let complete):
                return .complete(complete)
            case .failed(let error) where !CloudRelay.allowsSourcesFallback(after: error):
                return .failed(error)
            case .timedOut, .failed:
                let shouldRunDirectly = slot.withLock { state -> Bool in
                    guard case .idle = state else { return false }
                    state = .started
                    return true
                }
                if shouldRunDirectly {
                    hedge.cancel()
                    let result: Result<CloudRelay.SourceRead, any Error>
                    do { result = .success(try await sources(names)) }
                    catch { result = .failure(error) }
                    slot.withLock { state in
                        if case .started = state {
                            state = .completed(result)
                        }
                    }
                    switch result {
                    case .success(let read): return .fallback(read)
                    case .failure(let error): return .failed(error)
                    }
                }
                let hedgeOutcome = await withTaskCancellationHandler {
                    await hedge.value
                } onCancel: {
                    hedge.cancel()
                }
                switch hedgeOutcome {
                case .completed(.success(let read)):
                    return .fallback(read)
                case .completed(.failure(let error)):
                    return .failed(error)
                case .notStarted:
                    return .timedOut
                }
            }
        }
        guard case .timedOut = outcome else { return outcome }
        return slot.withLock { state in
            switch state {
            case .completed(.success(let read)):
                return .fallback(read)
            case .completed(.failure(let error)):
                return .failed(error)
            case .idle:
                state = .cancelled
                return .timedOut
            case .started, .cancelled:
                return .timedOut
            }
        }
    }
}

enum RelaySourceRefresh {
    static func names(in snapshot: ReadingCache.RelaySnapshot?) -> [String] {
        snapshot?.sources.map(\.id) ?? []
    }

    static func contents(from snapshot: ReadingCache.RelaySnapshot, histories: [String: RelayHistory],
                         read: CloudRelay.SourceRead, now: Date) -> CloudRelay.Contents {
        let fetched = Dictionary(read.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sources = snapshot.sources.compactMap { known -> CloudRelay.Source? in
            if read.missing.contains(known.id) { return nil }
            let retained = CloudRelay.Source(id: known.id, kind: recordKind(known.kind), label: known.label,
                                             modifiedAt: nil, envelope: known.envelope, needsNewerApp: false)
            guard let current = fetched[known.id] else { return retained }
            guard let envelope = current.envelope else {
                return current
            }
            return newer(envelope, than: known.envelope, now: now) ? current : retained
        }
        return CloudRelay.Contents(sources: sources, histories: histories.filter { id, _ in sources.contains { $0.id == id } })
    }

    static func removals(of snapshot: ReadingCache.RelaySnapshot, after read: CloudRelay.SourceRead, now: Date) -> [String: Date]? {
        var removed = snapshot.removals(after: snapshot.checkedAt, now: now)
        for source in snapshot.sources where read.missing.contains(source.id) {
            removed[source.id] = now
        }
        return removed.isEmpty ? nil : removed
    }

    static func newer(_ candidate: RelayEnvelope, than kept: RelayEnvelope, now: Date) -> Bool {
        ReadingFreshness.ordering(candidate.checkedAt, now: now) >= ReadingFreshness.ordering(kept.checkedAt, now: now)
    }

    static func recordKind(_ kind: CollectorKind?) -> String {
        switch kind {
        case .thisPhone, .otherPhone: "iphone"
        case .mac, nil: "mac"
        }
    }
}

extension ReadingCache {
    var historiesBySource: [String: RelayHistory] {
        var series: [String: [String: UsageHistory]] = [:]
        for item in items {
            guard let sourceID = item.sourceID else { continue }
            for (window, week) in item.history {
                series[sourceID, default: [:]][RelayHistory.key(provider: item.id, window: window)] = week
            }
        }
        return series.mapValues { RelayHistory(series: $0) }
    }
}
