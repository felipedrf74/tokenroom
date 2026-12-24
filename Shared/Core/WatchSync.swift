import Foundation
import Synchronization

enum WatchAccountKnowledge: String, Sendable, Equatable {
    case unknown
    case available
    case noAccount
    case readFailed

    init(_ check: RelayAccountCheck) {
        switch check {
        case .available: self = .available
        case .noAccount: self = .noAccount
        case .failed: self = .readFailed
        case .unavailable: self = .unknown
        }
    }
}

enum RelayAccountCheck: Sendable, Equatable {
    case available
    case noAccount
    case failed
    case unavailable
}

enum WatchHandoffAcceptance {
    static let accountCheckBudget: TimeInterval = 5

    enum Decision: Equatable, Sendable {
        case apply
        case hold
        case drop
    }

    static func signOutCutoff(now: Date, recordedCutoff: Date?, held: ReadingCache?) -> Date {
        guard recordedCutoff == nil, let held, !held.isSample, held.savedAt <= now else { return now }
        return held.savedAt.addingTimeInterval(-1)
    }

    static func decide(_ cache: ReadingCache, validated: Bool, account: WatchAccountKnowledge, signedOutAt: Date?) -> Decision {
        guard !cache.isSample, cache.v <= ReadingCache.version else { return .drop }
        if let signedOutAt, cache.savedAt <= signedOutAt { return .drop }
        if validated { return .apply }
        switch account {
        case .available, .noAccount, .readFailed: return .apply
        case .unknown: return .hold
        }
    }
}

enum WatchPendingHandoff {
    static let fileName = "readings-pending.json"

    static var defaultURL: URL? {
        AppGroup.containerURL?.appendingPathComponent(fileName)
    }

    static func save(_ cache: ReadingCache, at url: URL?) {
        guard let url, !cache.isSample else { return }
        try? cache.save(to: url)
    }

    static func load(at url: URL?, signedOutAt: Date?) -> ReadingCache? {
        guard let cache = url.flatMap(ReadingCache.load), !cache.isSample else { return nil }
        guard signedOutAt.map({ cache.savedAt > $0 }) != false else {
            clear(at: url)
            return nil
        }
        return cache
    }

    static func clear(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

enum WatchProblem: Equatable, Sendable {
    case noAccount
    case unreachable

    func afterPhoneData() -> WatchProblem? {
        self == .unreachable ? nil : self
    }
}

enum WatchBackgroundPhoneWake {
    static func hasPhoneOnlyReading(in cache: ReadingCache?, now: Date = .now) -> Bool {
        guard let cache, !cache.isSample else { return false }
        let macLive = liveMacProviderIDs(in: cache, now: now)
        if cache.items.contains(where: { $0.resolvedOrigin != .mac && !macLive.contains($0.id) }) {
            return true
        }
        let phoneSources = (cache.localSource.map { [$0] } ?? [])
            + (cache.relaySnapshot?.sources ?? []).filter { ($0.kind ?? CollectorKind(legacyLabel: $0.label)) != .mac }
        return phoneSources.contains { source in
            source.envelope.providers.contains { provider in
                !ReadingFreshness.explicitStates.contains(provider.state) && !macLive.contains(provider.id)
            }
        }
    }

    static func shouldWake(after outcome: RelayReadings.Outcome, cache: ReadingCache?, now: Date = .now) -> Bool {
        switch outcome {
        case .failed, .partial, .noAccount:
            true
        case .readings, .unavailable:
            hasPhoneOnlyReading(in: cache, now: now)
        }
    }

    private static func liveMacProviderIDs(in cache: ReadingCache, now: Date) -> Set<String> {
        var live: Set<String> = []
        for item in cache.items where item.resolvedOrigin == .mac {
            if ReadingFreshness.present(item.provider, fallback: cache.savedAt, now: now)?.isLive == true {
                live.insert(item.id)
            }
        }
        for source in cache.relaySnapshot?.sources ?? [] {
            let kind = source.kind ?? CollectorKind(legacyLabel: source.label)
            guard kind == .mac else { continue }
            for provider in source.envelope.providers {
                if ReadingFreshness.present(provider, fallback: source.envelope.checkedAt, now: now)?.isLive == true {
                    live.insert(provider.id)
                }
            }
        }
        return live
    }
}

enum WatchRefreshOrder {
    static let backgroundPhoneDelay: TimeInterval = 3

    private final class BackgroundFallback<Phone: Sendable>: Sendable {
        private struct State {
            var cloudFinished = false
            var task: Task<Phone, Never>?
            var reply: Phone?
            var completed = false
        }

        private let state = Mutex(State())

        func startIfPending(_ phone: @escaping @Sendable () async -> Phone) {
            state.withLock { state in
                guard !state.cloudFinished, state.task == nil else { return }
                state.task = Task { [weak self] in
                    let value = await phone()
                    if !Task.isCancelled {
                        self?.recordReply(value)
                    }
                    return value
                }
            }
        }

        func recordReply(_ value: Phone) {
            state.withLock {
                $0.reply = .some(value)
                $0.completed = true
            }
        }

        func finishCloud() -> (task: Task<Phone, Never>?, reply: Phone?, completed: Bool) {
            state.withLock { state in
                state.cloudFinished = true
                return (state.task, state.reply, state.completed)
            }
        }

        func completedReply() -> (reply: Phone?, completed: Bool) {
            state.withLock { ($0.reply, $0.completed) }
        }

        func setTask(_ task: Task<Phone, Never>) {
            state.withLock { $0.task = task }
        }

        func cancel() {
            let running = state.withLock { state -> Task<Phone, Never>? in
                state.cloudFinished = true
                let current = state.task
                state.task = nil
                return current
            }
            running?.cancel()
        }
    }

    @MainActor
    static func run<Cloud: Sendable, Phone: Sendable>(
        cloud: @escaping @Sendable () async -> Cloud,
        phone: @escaping @Sendable () async -> Phone,
        applyCloud: (Cloud) -> Bool,
        applyPhone: (Phone) -> Void
    ) async {
        let reply = Task { await phone() }
        let outcome = await cloud()
        guard applyCloud(outcome) else {
            reply.cancel()
            return
        }
        applyPhone(await reply.value)
    }

    @MainActor
    static func runBackground<Cloud: Sendable, Phone: Sendable>(
        cloud: @escaping @Sendable () async -> Cloud,
        phone: @escaping @Sendable () async -> Phone,
        phoneFallbackDelay: TimeInterval = backgroundPhoneDelay,
        applyCloud: (Cloud) -> Bool,
        shouldWakePhone: (Cloud) -> Bool,
        applyPhone: (Phone) -> Void
    ) async {
        let fallback = BackgroundFallback<Phone>()
        let timer = Task { @MainActor in
            if phoneFallbackDelay > 0 {
                do { try await Task.sleep(for: .seconds(phoneFallbackDelay)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            fallback.startIfPending(phone)
        }
        defer {
            timer.cancel()
            fallback.cancel()
        }
        let outcome = await cloud()
        timer.cancel()
        let snapshot = fallback.finishCloud()
        guard applyCloud(outcome), shouldWakePhone(outcome) else {
            fallback.cancel()
            return
        }
        if snapshot.completed, let value = snapshot.reply {
            applyPhone(value)
            return
        }
        if Task.isCancelled {
            if snapshot.task != nil {
                await Task.yield()
                let late = fallback.completedReply()
                if late.completed, let value = late.reply {
                    applyPhone(value)
                }
            }
            return
        }
        let reply: Task<Phone, Never>
        if let existing = snapshot.task {
            reply = existing
        } else {
            let started = Task {
                let value = await phone()
                if !Task.isCancelled {
                    fallback.recordReply(value)
                }
                return value
            }
            fallback.setTask(started)
            reply = started
        }
        let value = await withTaskCancellationHandler {
            await reply.value
        } onCancel: {
            reply.cancel()
        }
        let completed = fallback.completedReply()
        if completed.completed, let finished = completed.reply {
            applyPhone(finished)
        } else if !Task.isCancelled {
            applyPhone(value)
        }
    }
}
