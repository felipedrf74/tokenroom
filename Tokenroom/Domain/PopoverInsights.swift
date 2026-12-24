import Foundation

enum PopoverInsights {
    static let dailyLabel = "To last until reset"

    static func facts(window: RelayWindow, isStale: Bool, now: Date) -> [UsageFact] {
        guard window.isMetered, !window.isAwaitingReading(at: now), window.used.isFinite else { return [] }
        let remaining = max(0, 100 - min(max(window.used, 0), 100))
        var result = [UsageFact(label: isStale ? "Last remaining" : "Remaining",
                                value: WeeklyPair.remainingPercent(used: window.used), detail: window.displayTitle)]
        if !isStale, let reset = window.resetsAt, reset.timeIntervalSince(now) >= 86_400 {
            let perDay = remaining * 86_400 / reset.timeIntervalSince(now)
            let quota = window.windowKind == .weekly ? "the \(WindowNames.inSentence(window.displayTitle)) quota" : "this quota"
            result.append(UsageFact(label: dailyLabel,
                                    value: "\(perDay.formatted(.number.precision(.fractionLength(1))))% a day",
                                    detail: "of \(quota)"))
        }
        return result
    }

    static func remaining(_ window: RelayWindow, now: Date) -> String? {
        guard window.isMetered, window.used.isFinite, !window.isAwaitingReading(at: now) else { return nil }
        return "\(WeeklyPair.remainingPercent(used: window.used)) left"
    }

    static func detailFacts(window: RelayWindow, pace: Pace?, isStale: Bool, now: Date, timeZone: TimeZone = .current) -> [UsageFact] {
        let daily = facts(window: window, isStale: isStale, now: now).filter { $0.label == dailyLabel }
        guard window.isMetered, !window.isAwaitingReading(at: now), let pace else { return daily }
        if pace.isProjected {
            guard let runsOut = pace.runsOutAt, runsOut > now else {
                return [UsageFact(label: "Pace", value: "May have run out", detail: "Projected from the last reading")] + daily
            }
            return [UsageFact(label: "Pace", value: "Runs out \(Pace.shortMoment(runsOut, now: now, timeZone: timeZone))", detail: "Projected from the last reading")] + daily
        }
        guard !isStale else { return daily }
        return [UsageFacts.paceFact(pace, now: now, timeZone: timeZone)] + daily
    }

    static func mayRunOut(_ moment: Date, now: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let isToday = calendar.isDate(moment, inSameDayAs: now)
        return "May run out \(isToday ? "at " : "")\(Pace.shortMoment(moment, now: now, timeZone: timeZone))"
    }

    static func resetMoment(_ window: RelayWindow, now: Date, timeZone: TimeZone = .current) -> String? {
        guard let reset = window.resetsAt, reset > now, !window.isAwaitingReading(at: now) else { return nil }
        guard reset.timeIntervalSince(now) >= 6 * 86_400 else { return Pace.shortMoment(reset, now: now, timeZone: timeZone) }
        var style = Date.FormatStyle().month(.abbreviated).day().hour().minute()
        style.timeZone = timeZone
        return reset.formatted(style)
    }

    static func exactReset(_ window: RelayWindow, now: Date, timeZone: TimeZone = .current) -> String? {
        if window.isAwaitingReading(at: now) { return "Reset · awaiting reading" }
        guard let relative = RelativeTime.resets(window.resetsAt, now: now) else { return nil }
        return [relative.capitalizedFirst, resetMoment(window, now: now, timeZone: timeZone)].compactMap { $0 }.joined(separator: " · ")
    }
}
