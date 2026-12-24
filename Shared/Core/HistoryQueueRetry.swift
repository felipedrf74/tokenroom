import Foundation
import Synchronization

struct HistoryQueueOutcome: Sendable {
    struct Failure: Sendable {
        let snapshot: QuotaSnapshot
        let domain: String
        let code: Int

        init(_ snapshot: QuotaSnapshot, _ error: any Error) {
            self.snapshot = snapshot
            domain = (error as NSError).domain
            code = (error as NSError).code
        }
    }

    var queued: [QuotaSnapshot] = []
    var failures: [Failure] = []

    var isComplete: Bool { failures.isEmpty }

    func retryDate(after readRetryAt: Date?, now: Date) -> Date? {
        readRetryAt ?? (isComplete ? nil : now)
    }
}

final class HistoryQueueRetry: Sendable {
    static let widgets = HistoryQueueRetry()

    private struct Slot: Hashable {
        let provider: Provider
        let hour: Date

        init(_ snapshot: QuotaSnapshot) {
            provider = snapshot.provider
            hour = UsageHistory.hourStart(snapshot.fetchedAt)
        }
    }

    private struct Pending {
        var generation: String?
        var revisions: [String: UUID] = [:]
        var readings: [Slot: QuotaSnapshot] = [:]
    }

    private let pending = Mutex(Pending())

    var hasPending: Bool {
        pending.withLock { !$0.readings.isEmpty }
    }

    func queue(
        _ readings: [QuotaSnapshot],
        in directory: URL?,
        generation: String? = nil,
        now: Date = .now,
        revisions: [String: UUID] = [:],
        write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    ) -> HistoryQueueOutcome {
        pending.withLock { pending in
            if pending.generation != generation {
                pending = Pending(generation: generation)
            }
            let cutoff = now.addingTimeInterval(-Double(UsageHistory.capacity) * UsageHistory.step)
            var latest = pending.readings.filter { slot, _ in
                slot.hour >= cutoff && pending.revisions[slot.provider.id] == revisions[slot.provider.id]
            }
            pending.revisions = revisions
            for reading in readings {
                let slot = Slot(reading)
                if let held = latest[slot], held.fetchedAt > reading.fetchedAt { continue }
                latest[slot] = reading
            }
            let groups = Dictionary(grouping: latest.values) { reading -> Provider? in
                revisions[reading.provider.id] == nil ? nil : reading.provider
            }
            var outcome = HistoryQueueOutcome()
            for (provider, snapshots) in groups {
                let folder: URL?
                if let provider, let revision = revisions[provider.id] {
                    folder = PhoneHistory.cache(for: provider, revision: revision, in: directory)
                } else {
                    folder = directory
                }
                let result = HistoryStore.queue(snapshots.sorted { $0.fetchedAt < $1.fetchedAt }, in: folder, now: now, write: write)
                outcome.queued += result.queued
                outcome.failures += result.failures
            }
            pending.readings = Dictionary(outcome.failures.map { (Slot($0.snapshot), $0.snapshot) }, uniquingKeysWith: { _, later in later })
            return outcome
        }
    }
}
