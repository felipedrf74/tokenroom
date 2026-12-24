import Foundation

struct Connectivity: Equatable {
    private(set) var isAsleep = false
    private(set) var unreached: Set<Provider> = []
    private(set) var retrying: Set<Provider> = []
    private var recovering: Set<Provider> = []
    private var returnedAt: Date?
    private var recoveredAt: Date?

    init() {}

    mutating func fellAsleep() {
        self = Connectivity()
        isAsleep = true
    }

    mutating func woke(at now: Date) {
        guard isAsleep else { return }
        isAsleep = false
        if returnedAt != nil { returnedAt = now }
    }

    mutating func networkReturned(at now: Date) { returnedAt = now }

    func returned(after date: Date) -> Bool { returnedAt.map { $0 > date } ?? false }

    mutating func neverLeft(_ provider: Provider) {
        unreached.insert(provider)
        if !recovering.contains(provider) { retrying.insert(provider) }
    }

    mutating func gotOut(_ provider: Provider) -> Bool {
        retrying.remove(provider)
        return unreached.remove(provider) != nil
    }

    mutating func retried(_ providers: Set<Provider>) { retrying.subtract(providers) }

    mutating func keep(where isOn: (Provider) -> Bool) { unreached = unreached.filter(isOn) }

    func recoveryDelay(at now: Date) -> TimeInterval {
        let earliest = recoveredAt.map { $0 <= now ? $0.addingTimeInterval(QuotaStore.recoverySpacing) : now } ?? now
        return max(QuotaStore.networkSettles, earliest.timeIntervalSince(now))
    }

    mutating func beginRecovery(at now: Date) {
        recoveredAt = now
        recovering = unreached
    }

    mutating func endRecovery() { recovering = [] }
}
