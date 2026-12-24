import Foundation

struct ICloudLink: Equatable {
    enum Need: Equatable {
        case account
        case action(String)
        case entitlement
    }

    struct Wait: Equatable {
        let message: String
        let from: Date
        let until: Date

        func holds(at now: Date) -> Bool { from <= now && now < until }
    }

    struct Refusal: Equatable {
        let message: String
        let payload: Int?
        let at: Date
    }

    enum Trouble: Equatable {
        case needs(Need)
        case lost(Wait)
        case refused(Refusal)
    }

    private(set) var trouble: Trouble?
    private(set) var asked: Wait?
    private(set) var sentAt: Date?
    private var losses = 0
    private var hasTriedOnReturn = false

    var need: Need? {
        if case .needs(let need) = trouble { need } else { nil }
    }

    private var lost: Wait? {
        if case .lost(let wait) = trouble { wait } else { nil }
    }

    var refusal: Refusal? {
        if case .refused(let refusal) = trouble { refusal } else { nil }
    }

    var isWell: Bool { trouble == nil && asked == nil }

    var retryAt: Date? { [asked, lost].compactMap { $0?.until }.max() }

    func heldUntil(at now: Date) -> Date? {
        [asked, lost].compactMap { $0 }.filter { $0.holds(at: now) }.map(\.until).max()
    }

    func isAsked(at now: Date) -> Bool { asked?.holds(at: now) ?? false }

    var failure: (message: String, retry: RelayPublisher.Retry)? {
        if let refusal { return (refusal.message, .nextCheck) }
        guard let retryAt, let message = (lost ?? asked)?.message else { return nil }
        return (message, .at(retryAt))
    }

    var nextLostDelay: TimeInterval {
        min(RelayPublisher.minimumInterval, RelayPublisher.connectionRetry * pow(2, Double(losses)))
    }

    var triesOnReturn: Bool { lost != nil && !hasTriedOnReturn }

    mutating func accepted(at now: Date, since before: ICloudLink) {
        sentAt = now
        losses = 0
        hasTriedOnReturn = false
        if asked == before.asked { asked = nil }
        if trouble == before.trouble { trouble = nil }
    }

    mutating func lose(_ message: String, from: Date, until: Date) {
        losses = min(losses + 1, 10)
        trouble = .lost(Wait(message: message, from: from, until: until))
    }

    mutating func ask(_ message: String, from: Date, until: Date) {
        if lost == nil { trouble = nil }
        guard !isAsked(at: from) || asked.map({ $0.until < until }) ?? true else { return }
        asked = Wait(message: message, from: from, until: until)
    }

    mutating func refuse(_ refusal: Refusal) { trouble = .refused(refusal) }

    mutating func require(_ need: Need) { trouble = .needs(need) }

    mutating func networkReturned(isProven: Bool) {
        guard lost != nil, isProven || !hasTriedOnReturn else { return }
        hasTriedOnReturn = true
        trouble = nil
    }

    mutating func woke() {
        hasTriedOnReturn = false
        if lost != nil { trouble = nil }
    }

    mutating func turnedOn() {
        let asked = asked
        self = ICloudLink()
        self.asked = asked
    }
}
