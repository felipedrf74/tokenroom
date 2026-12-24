import Foundation

protocol LenientDetail: Codable, Sendable {}

extension KeyedDecodingContainer {
    func decodeIfPresent<Detail: LenientDetail>(_ type: Detail.Type, forKey key: Key) throws -> Detail? {
        try? decode(type, forKey: key)
    }
}

struct DailySpend: Equatable, LenientDetail {
    static let longestMonth = 31
    static let recentDays = 7
    static let fullDaysNeeded = 3

    struct Projection: Equatable, Sendable {
        var total: Double
        var fullDays: Int
    }

    var start: Date
    var totals: [Double]

    static func day(of date: Date, from start: Date) -> Int? {
        let days = (date.timeIntervalSince(start) / 86_400).rounded(.down)
        return (0..<Double(longestMonth)).contains(days) ? Int(days) : nil
    }

    static func rounded(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }

    func total(on day: Int) -> Double? {
        totals.indices.contains(day) ? totals[day] : nil
    }

    func recentFullDays(before today: Int) -> [Double] {
        Array(totals.prefix(max(today, 0)).dropFirst(max(today - Self.recentDays, 0)))
    }

    func projection(spent: Double, monthEnd: Date, readAt: Date) -> Projection? {
        guard spent > 0, let today = Self.day(of: readAt, from: start) else { return nil }
        let recent = recentFullDays(before: today)
        guard recent.count >= Self.fullDaysNeeded, let highest = recent.max(), let lowest = recent.min() else { return nil }
        let usual = max((recent.reduce(0, +) - highest - lowest) / Double(recent.count - 2), 0)
        let monthDays = Int((monthEnd.timeIntervalSince(start) / 86_400).rounded())
        let unreported = max(today - totals.count, 0)
        let restOfToday = max(usual - (total(on: today) ?? 0), 0)
        let ahead = max(monthDays - today - 1, 0)
        return Projection(total: spent + restOfToday + usual * Double(unreported + ahead), fullDays: recent.count)
    }
}

struct DailySpendSummary: Equatable, Sendable {
    var facts: [UsageFact]
    var bars: [Double]
    var slots: Int
    var today: Int
    var firstDay: String
    var lastDay: String
    var highest: String?
    var note: String

    init?(window: RelayWindow, checkedAt: Date?, isLive: Bool, namesEstimate: Bool = true, now: Date) {
        guard let days = window.days, !days.totals.isEmpty, let amount = window.amount, let monthEnd = window.resetsAt, now < monthEnd else { return nil }
        let readAt = checkedAt ?? now
        guard let read = DailySpend.day(of: readAt, from: days.start) else { return nil }
        let isToday = DailySpend.day(of: now, from: days.start) == read
        let style = Date.FormatStyle(timeZone: Calendar.gregorianUTC.timeZone).month(.abbreviated).day()
        func name(_ day: Int) -> String { days.start.addingTimeInterval(Double(day) * 86_400 + 43_200).formatted(style) }
        func value(_ total: Double?) -> String { total.map { AmountFormat.spent($0, unit: amount.unit) } ?? "None yet" }

        facts = [UsageFact(label: isToday ? "Today" : name(read), value: value(days.total(on: read)), detail: isToday ? nil : "At the last check")]
        if read > 0 {
            facts.append(UsageFact(label: isToday ? "Yesterday" : name(read - 1), value: value(days.total(on: read - 1))))
        }
        if read >= DailySpend.recentDays - 1 {
            let week = days.totals.prefix(read + 1).dropFirst(read + 1 - DailySpend.recentDays).reduce(0, +)
            facts.append(UsageFact(label: isToday ? "Last 7 days" : "7 days to \(name(read))", value: value(week)))
        }

        let peak = days.totals.max() ?? 0
        bars = days.totals.map { peak > 0 ? max($0, 0) / peak : 0 }
        today = read
        slots = max(Int((monthEnd.timeIntervalSince(days.start) / 86_400).rounded()), days.totals.count)
        firstDay = name(0)
        lastDay = name(slots - 1)
        highest = peak > 0 ? days.totals.firstIndex(of: peak).map { "Highest \(AmountFormat.spent(peak, unit: amount.unit)) on \(name($0))" } : nil

        var notes: [String] = []
        if isLive {
            if let projection = Forecast.dailyProjection(for: window, checkedAt: checkedAt, now: now) {
                let estimate = namesEstimate ? "About \(AmountFormat.projected(projection.total, unit: amount.unit)) for the month," : "The month's estimate is"
                notes.append("\(estimate) based on the last \(projection.fullDays) full days without the highest and lowest.")
            } else if days.recentFullDays(before: read).count < DailySpend.fullDaysNeeded {
                notes.append("An estimate for the month needs \(DailySpend.fullDaysNeeded) full days.")
            }
        }
        notes.append("Days start at midnight UTC.")
        note = notes.joined(separator: " ")
    }

    var spoken: String {
        let values = facts.map { "\($0.label) \($0.value)" }
        return (values + [highest].compactMap { $0 }).joined(separator: ", ")
    }
}
