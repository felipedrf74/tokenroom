import Foundation

struct SessionActivityState: Codable, Hashable, Sendable {
    var used: Double
    var resetsAt: Date
    var isStale: Bool
    var warnedRunsOut: Bool? = nil
    var awaitingReading: Bool? = nil
    var checkedAt: Date? = nil
    var paceTone: PaceTone? = nil
}

enum LiveActivityFreshness {
    static func staleDate(resetsAt: Date, checkedAt: Date?) -> Date {
        guard let checkedAt else { return resetsAt }
        return min(resetsAt, ReadingFreshness.stalePresentationDate(checkedAt: checkedAt))
    }

    static let checkStep: TimeInterval = 5 * 60

    static func needsUpdate(from old: SessionActivityState, to new: SessionActivityState, now: Date = .now) -> Bool {
        var comparable = new
        comparable.checkedAt = old.checkedAt
        if case .early(let before) = old.paceTone, case .early(let after) = new.paceTone,
           min(80, max(15, before)) == min(80, max(15, after)) {
            comparable.paceTone = old.paceTone
        }
        if comparable != old { return true }
        guard let checked = new.checkedAt else { return false }
        guard let before = old.checkedAt else { return true }
        if ReadingFreshness.isFuture(before, now: now), !ReadingFreshness.isFuture(checked, now: now) { return true }
        return checked.timeIntervalSince(before) >= checkStep
    }
}

extension SessionActivityState {
    func shown(isStale activityIsStale: Bool, now: Date = .now) -> SessionActivityState {
        var result = self
        if resetsAt <= now || (activityIsStale && checkedAt == nil) {
            result.isStale = true
            result.awaitingReading = true
            return result
        }
        if activityIsStale || checkedAt.map({ ReadingFreshness.isStale($0, now: now) }) == true {
            result.isStale = true
        }
        if let checkedAt, ReadingFreshness.isFuture(checkedAt, now: now) {
            result.checkedAt = nil
        }
        return result
    }

    var isStaleBeforeReset: Bool {
        isStale && awaitingReading != true && checkedAt != nil
    }
}
