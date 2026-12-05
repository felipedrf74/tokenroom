import Foundation
import Synchronization

/// Reusable deterministic gate for coordinating concurrent async work in tests without wall-clock sleeps.
final class AsyncTestGate: Sendable {
    private struct State {
        var opened = false
        var entered = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
        var throwingWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
        var cancelledWaiters: Set<UUID> = []
        var arrivalWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state = Mutex(State())

    func wait() async {
        let shouldSuspend = state.withLock { state -> Bool in
            state.entered += 1
            return !state.opened
        }
        notifyArrivals()
        guard shouldSuspend else { return }
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                if state.opened { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func waitCancellable() async throws {
        try Task.checkCancellation()
        let shouldSuspend = state.withLock { state -> Bool in
            state.entered += 1
            return !state.opened
        }
        notifyArrivals()
        guard shouldSuspend else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                enum Action { case resumeOK, resumeCancelled, suspend }
                let action = state.withLock { state -> Action in
                    if state.cancelledWaiters.remove(id) != nil {
                        return .resumeCancelled
                    }
                    if state.opened {
                        return .resumeOK
                    }
                    state.throwingWaiters[id] = continuation
                    return .suspend
                }
                switch action {
                case .resumeOK:
                    continuation.resume()
                case .resumeCancelled:
                    continuation.resume(throwing: CancellationError())
                case .suspend:
                    break
                }
            }
        } onCancel: {
            let cancelled = state.withLock { state -> CheckedContinuation<Void, Error>? in
                if let pending = state.throwingWaiters.removeValue(forKey: id) {
                    return pending
                }
                state.cancelledWaiters.insert(id)
                return nil
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    func waitUntilEntered(_ count: Int = 1) async {
        let ready = state.withLock { $0.entered >= count }
        if ready { return }
        await withCheckedContinuation { continuation in
            let alreadyReady = state.withLock { state -> Bool in
                if state.entered >= count { return true }
                state.arrivalWaiters.append((count, continuation))
                return false
            }
            if alreadyReady { continuation.resume() }
        }
    }

    var enteredCount: Int {
        state.withLock { $0.entered }
    }

    func open() {
        let (waiters, throwingWaiters) = state.withLock { state -> ([CheckedContinuation<Void, Never>], [CheckedContinuation<Void, Error>]) in
            state.opened = true
            let list = state.waiters
            let throwing = Array(state.throwingWaiters.values)
            state.waiters = []
            state.throwingWaiters = [:]
            return (list, throwing)
        }
        waiters.forEach { $0.resume() }
        throwingWaiters.forEach { $0.resume() }
    }

    private func notifyArrivals() {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            var toResume: [CheckedContinuation<Void, Never>] = []
            var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
            for item in state.arrivalWaiters {
                if state.entered >= item.target {
                    toResume.append(item.continuation)
                } else {
                    remaining.append(item)
                }
            }
            state.arrivalWaiters = remaining
            return toResume
        }
        ready.forEach { $0.resume() }
    }
}

/// Deterministic splitmix64 PRNG so randomized property tests are reproducible across CI runs.
struct DeterministicTestRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
