import Foundation

struct LiveDemand: Codable, Equatable, Sendable {
    struct Viewer: Codable, Equatable, Sendable {
        var requestedAt: Date
        var until: Date
    }

    static let recordName = "demand-live"
    static let lifetime: TimeInterval = 150
    static let renewal: TimeInterval = 60
    static let session: TimeInterval = 10 * 60
    static let clockAllowance: TimeInterval = 60

    var v = 1
    var viewers: [String: Viewer] = [:]

    func active(at now: Date) -> [String: Viewer] {
        viewers.filter { _, viewer in
            viewer.until > now && viewer.until.timeIntervalSince(now) <= Self.lifetime + Self.clockAllowance
        }
    }

    func requesting(_ viewer: String, requestedAt: Date, until: Date, now: Date) -> LiveDemand {
        var next = LiveDemand(v: v, viewers: active(at: now))
        next.viewers[viewer] = Viewer(requestedAt: requestedAt, until: until)
        return next
    }

    func releasing(_ viewer: String, requestedAt: Date, now: Date) -> LiveDemand {
        var next = LiveDemand(v: v, viewers: active(at: now))
        if let asked = next.viewers[viewer]?.requestedAt, abs(asked.timeIntervalSince(requestedAt)) < 0.5 { next.viewers[viewer] = nil }
        return next
    }

    func encoded() throws -> Data {
        try RelayEnvelope.encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> LiveDemand {
        try RelayEnvelope.decoder.decode(LiveDemand.self, from: data)
    }
}

struct RelayLive: Codable, Equatable, Sendable {
    var answers = true
    var served: [String: Date] = [:]
    var until: Date?
    var checks: [String: String]? = nil
    var eligibleAt: [String: Date]? = nil

    func note(for provider: RelayProvider, viewer: String, request: Date, now: Date) -> String? {
        guard answering(viewer, requestedAt: request, at: now) else { return nil }
        if provider.windows.contains(where: { window in
            window.observedAt.map { ReadingFreshness.isFuture($0, now: now) } == true
        }) { return "Mac answered · check device clocks" }
        if let date = eligibleAt?[provider.id], date > now, checks?[provider.id] == nil || checks?[provider.id] == "failed" {
            return "Mac answered · retry after " + date.formatted(date: .omitted, time: .shortened)
        }
        switch checks?[provider.id] {
        case "failed": return "Mac answered · check failed"
        case "partial": return "Mac answered · some limits updated"
        case "changed", "same", "checked":
            guard provider.isLive, let checked = provider.checkedAt ?? provider.fetchedAt,
                  !ReadingFreshness.isStale(checked, now: now) else { return "Mac answered · last reading retained" }
            if checks?[provider.id] == "same" { return "Checked · unchanged" }
            return checks?[provider.id] == "changed" ? "Usage updated" : "Checked by Mac"
        default: return "Mac answered · waiting for a new check"
        }
    }

    func isLive(at now: Date) -> Bool {
        until.map { $0 > now } ?? false
    }

    func answered(_ viewer: String, requestedAt: Date) -> Bool {
        served[viewer].map { abs($0.timeIntervalSince(requestedAt)) < 0.5 } ?? false
    }

    func answering(_ viewer: String, requestedAt: Date, at now: Date) -> Bool {
        isLive(at: now) && answered(viewer, requestedAt: requestedAt)
    }
}

struct LiveResponder: Equatable, Sendable {
    enum Decision: Equatable, Sendable {
        case none
        case answer(floor: TimeInterval)
    }

    static let answerFloor: TimeInterval = 60
    static let liveFloor: TimeInterval = 120
    static let idlePoll: TimeInterval = 15
    static let livePoll: TimeInterval = 5
    static let recentlyLive: TimeInterval = 10 * 60
    static let restingPoll: TimeInterval = 25
    static let restingRetry: TimeInterval = 2 * idlePoll - restingPoll

    private(set) var served: [String: Date] = [:]
    private(set) var until: Date?
    private(set) var lastRound: Date?
    private(set) var lastUntil: Date?

    var relayLive: RelayLive {
        RelayLive(answers: true, served: served, until: until)
    }

    func isLive(at now: Date) -> Bool {
        until.map { $0 > now } ?? false
    }

    func pollInterval(at now: Date, asked: Bool = true, missedAfter waited: TimeInterval? = nil) -> TimeInterval {
        let recent = lastUntil.map { (0..<Self.recentlyLive).contains(now.timeIntervalSince($0)) } ?? false
        if isLive(at: now) || recent { return Self.livePoll }
        if let waited { return waited == Self.restingPoll ? Self.restingRetry : Self.idlePoll }
        return asked ? Self.idlePoll : Self.restingPoll
    }

    mutating func observe(_ demand: LiveDemand?, now: Date) -> Decision {
        let active = demand?.active(at: now) ?? [:]
        guard !active.isEmpty else {
            served = [:]
            until = nil
            lastRound = nil
            return .none
        }
        until = active.values.map(\.until).max()
        lastUntil = until
        let asking = active.filter { id, viewer in served[id] != viewer.requestedAt }
        served = served.filter { active[$0.key] != nil }
        if !asking.isEmpty {
            for (id, viewer) in asking { served[id] = viewer.requestedAt }
            lastRound = now
            return .answer(floor: Self.answerFloor)
        }
        if let lastRound, (0..<Self.liveFloor).contains(now.timeIntervalSince(lastRound)) { return .none }
        lastRound = now
        return .answer(floor: Self.liveFloor)
    }

    mutating func reset() {
        self = LiveResponder()
    }
}
