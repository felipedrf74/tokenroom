import Foundation

struct UsageParts: Equatable, LenientDetail {
    static let mostRows = 5
    static let other = "Other"

    enum Kind: String, Codable, Sendable {
        case models, surfaces, tools, periods, balance
    }

    struct Row: Equatable, Codable, Sendable {
        var name: String
        var value: Double
    }

    let kind: Kind
    private(set) var rows: [Row]
    var billed: Double? = nil

    init(kind: Kind, rows: [Row], billed: Double? = nil) {
        let known = Self.known(rows.map { ($0.name, $0.value) }, kind: kind)
        self.init(kind: kind, named: known.rows, rest: known.rest, billed: billed)
    }

    private init(kind: Kind, named: [Row], rest: Double, billed: Double?) {
        self.kind = kind
        self.rows = DailySpend.rounded(rest) == 0 ? named : named + [Row(name: Self.other, value: DailySpend.rounded(rest))]
        self.billed = billed
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try values.decode(Kind.self, forKey: .kind), rows: try values.decode([Row].self, forKey: .rows),
                  billed: try values.decodeIfPresent(Double.self, forKey: .billed))
    }

    init?(kind: Kind, items: [(name: String?, value: Double)], billed: Double? = nil) {
        var (named, rest) = Self.known(items, kind: kind)
        named = named.filter { DailySpend.rounded($0.value) != 0 }.sorted { ($1.value, $0.name) < ($0.value, $1.name) }
        let most = DailySpend.rounded(rest) != 0 || named.count > Self.mostRows ? Self.mostRows - 1 : Self.mostRows
        rest += named.dropFirst(most).reduce(0) { $0 + $1.value }
        self.init(kind: kind, named: named.prefix(most).map { Row(name: $0.name, value: DailySpend.rounded($0.value)) }, rest: rest,
                  billed: billed.flatMap { $0.isFinite && $0 > 0 ? DailySpend.rounded($0) : nil })
        guard !rows.isEmpty else { return nil }
    }

    private static func known(_ items: [(name: String?, value: Double)], kind: Kind) -> (rows: [Row], rest: Double) {
        var rows: [Row] = [], rest = 0.0
        for item in items where item.value.isFinite {
            guard let name = PublicUsageName.known(item.name, kind: kind) else {
                rest += item.value
                continue
            }
            if let index = rows.firstIndex(where: { $0.name == name }) { rows[index].value += item.value } else { rows.append(Row(name: name, value: item.value)) }
        }
        return (rows, rest)
    }

    static func balance(granted: Double?, paid: Double?) -> UsageParts? {
        guard let granted, let paid, granted != 0, paid != 0 else { return nil }
        return UsageParts(kind: .balance, items: [(PublicUsageName.granted, granted), (PublicUsageName.paid, paid)])
    }
}

struct UsagePartsSummary: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        var label: String
        var value: String
    }

    var title: String
    var total: String?
    var rows: [Row]
    var note: String?

    init?(window: RelayWindow, checkedAt: Date?, now: Date) {
        guard let parts = window.parts, !window.isAwaitingReading(at: now) else { return nil }
        let unit = window.amount?.unit ?? ""
        let sum = parts.rows.reduce(0) { $0 + $1.value }
        func matches(_ shown: Double?, within step: Double) -> Bool { shown.map { abs($0 - sum) <= step } ?? false }

        switch parts.kind {
        case .models:
            title = unit.isEmpty ? "By model" : "\(unit.capitalizedFirst) by model"
            rows = parts.rows.map { Row(label: $0.name, value: AmountFormat.spent($0.value, unit: "")) }
            total = matches(window.amount?.used, within: 0.05) ? AmountFormat.text(sum, unit: unit) : nil
            note = parts.billed.flatMap { $0 >= 0.005 ? "\(AmountFormat.text($0, unit: "usd")) billed beyond the plan." : nil }
        case .surfaces:
            title = "Where it was used"
            rows = parts.rows.map { Row(label: $0.name, value: $0.value > 0 && $0.value < 0.5 ? "<1%" : "\(TokenroomFormat.percentText($0.value))%") }
            total = matches(window.used, within: 0.5) ? "\(TokenroomFormat.percentText(sum))%" : nil
            note = "Shares as Claude reports them."
        case .tools:
            title = "Uses by tool"
            rows = parts.rows.map { Row(label: $0.name, value: AmountFormat.text($0.value, unit: "")) }
        case .periods:
            title = "Spend by period"
            rows = parts.rows.compactMap { row in
                guard let period = Period(rawValue: row.name), period.stillRuns(since: checkedAt ?? now, now: now) else { return nil }
                return Row(label: period.label, value: AmountFormat.spent(row.value, unit: unit))
            }
            note = "These periods overlap, so they don't add up. Days start at midnight UTC."
        case .balance:
            title = "In this balance"
            rows = parts.rows.map { Row(label: $0.name, value: AmountFormat.text($0.value, unit: unit)) }
            total = matches(window.amount?.remainingOrComputed, within: 0.01) ? AmountFormat.text(sum, unit: unit) : nil
        }
        guard !rows.isEmpty else { return nil }
    }

    enum Period: String {
        case month, week, day

        var label: String {
            switch self {
            case .month: "This month"
            case .week: "This week"
            case .day: "Today"
            }
        }

        func stillRuns(since read: Date, now: Date) -> Bool {
            var calendar = Calendar.gregorianUTC
            calendar.firstWeekday = 2
            let unit: Calendar.Component = self == .month ? .month : self == .week ? .weekOfYear : .day
            return calendar.isDate(read, equalTo: now, toGranularity: unit)
        }
    }
}
