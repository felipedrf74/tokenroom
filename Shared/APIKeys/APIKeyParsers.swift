import Foundation

enum OpenRouterParser {
    static func snapshot(from data: Data, fetchedAt: Date = .now, calendar: Calendar = .gregorianUTC) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        let key = JSONFlex.dictionary(root["data"]) ?? root
        var window: QuotaWindow
        if let limit = JSONFlex.number(key["limit"]), limit > 0 {
            guard let reported = JSONFlex.number(key["limit_remaining"]), reported.isFinite else { throw ProviderError.parse }
            let remaining = min(max(reported, 0), limit)
            let used = limit - remaining
            let period = Self.period(JSONFlex.string(key["limit_reset"]), now: fetchedAt, calendar: calendar)
            window = QuotaWindow(
                id: "key-limit",
                kind: period.kind,
                title: period.title,
                usedPercent: JSONFlex.clampPercent(used / limit * 100),
                resetsAt: period.end,
                startsAt: period.start,
                amount: QuotaAmount(used: used, limit: limit, remaining: remaining, unit: "usd")
            )
        } else if let monthly = JSONFlex.number(key["usage_monthly"]) {
            let month = Self.period("monthly", now: fetchedAt, calendar: calendar)
            window = QuotaWindow(
                id: "usage-month",
                kind: .monthly,
                title: "This month",
                usedPercent: 0,
                resetsAt: month.end,
                startsAt: month.start,
                amount: QuotaAmount(used: monthly, unit: "usd"),
                metered: false
            )
        } else if let total = JSONFlex.number(key["usage"]) {
            window = QuotaWindow(
                id: "usage-total",
                kind: .pool,
                title: "All time",
                usedPercent: 0,
                resetsAt: nil,
                amount: QuotaAmount(used: total, unit: "usd"),
                metered: false
            )
        } else {
            throw ProviderError.parse
        }
        window.parts = periods(key)
        return QuotaSnapshot(
            provider: .openrouter,
            usedPercent: window.usedPercent,
            resetsAt: window.resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: window.title,
            windows: [window],
            planLabel: (key["is_free_tier"] as? Bool) == true ? "Free tier" : nil
        )
    }

    static func periods(_ key: [String: Any]) -> UsageParts? {
        let rows = [("month", "usage_monthly"), ("week", "usage_weekly"), ("day", "usage_daily")].compactMap { name, field in
            JSONFlex.number(key[field]).map { UsageParts.Row(name: name, value: DailySpend.rounded($0)) }
        }
        return rows.contains { $0.value > 0 } ? UsageParts(kind: .periods, rows: rows) : nil
    }

    static func period(_ reset: String?, now: Date, calendar: Calendar) -> (kind: WindowKind, title: String, start: Date?, end: Date?) {
        switch reset?.lowercased() {
        case "daily":
            let start = calendar.startOfDay(for: now)
            return (.daily, "Today", start, calendar.date(byAdding: .day, value: 1, to: start))
        case "weekly":
            var iso = calendar
            iso.firstWeekday = 2
            let start = iso.dateInterval(of: .weekOfYear, for: now)?.start
            return (.weekly, "This week", start, start.flatMap { iso.date(byAdding: .day, value: 7, to: $0) })
        case "monthly":
            let start = calendar.dateInterval(of: .month, for: now)?.start
            return (.monthly, "This month", start, start.flatMap { calendar.date(byAdding: .month, value: 1, to: $0) })
        default:
            return (.pool, "Key limit", nil, nil)
        }
    }
}

enum DeepSeekParser {
    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        guard let infos = JSONFlex.array(root["balance_infos"]) else { throw ProviderError.parse }
        let windows = infos.compactMap { item -> QuotaWindow? in
            guard let info = JSONFlex.dictionary(item),
                  let currency = JSONFlex.string(info["currency"])?.lowercased(),
                  let total = JSONFlex.number(info["total_balance"])
            else { return nil }
            return QuotaWindow(
                id: "balance-\(currency)",
                kind: .pool,
                title: "Balance",
                usedPercent: 0,
                resetsAt: nil,
                amount: QuotaAmount(remaining: total, unit: currency),
                metered: false,
                parts: .balance(granted: JSONFlex.number(info["granted_balance"]), paid: JSONFlex.number(info["topped_up_balance"]))
            )
        }
        guard let primary = windows.first else { throw ProviderError.parse }
        return QuotaSnapshot(
            provider: .deepseek,
            usedPercent: 0,
            resetsAt: nil,
            fetchedAt: fetchedAt,
            primaryTitle: primary.title,
            windows: windows,
            planLabel: (root["is_available"] as? Bool) == false ? "Balance used up" : nil
        )
    }
}

enum MoonshotParser {
    static func snapshot(from data: Data, region: String?, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        guard let balance = JSONFlex.dictionary(root["data"]),
              let available = JSONFlex.number(balance["available_balance"])
        else { throw ProviderError.parse }
        let window = QuotaWindow(
            id: "balance",
            kind: .pool,
            title: "Balance",
            usedPercent: 0,
            resetsAt: nil,
            amount: QuotaAmount(remaining: available, unit: MoonshotEndpoint.isChina(region) ? "cny" : "usd"),
            metered: false,
            parts: .balance(granted: JSONFlex.number(balance["voucher_balance"]), paid: JSONFlex.number(balance["cash_balance"]))
        )
        return QuotaSnapshot(provider: .moonshot, usedPercent: 0, resetsAt: nil, fetchedAt: fetchedAt, primaryTitle: window.title, windows: [window])
    }
}

enum MoonshotEndpoint {
    static func isChina(_ region: String?) -> Bool {
        region?.lowercased() == "china"
    }

    static func balanceURL(region: String?) -> URL {
        URL(string: isChina(region) ? "https://api.moonshot.cn/v1/users/me/balance" : "https://api.moonshot.ai/v1/users/me/balance")!
    }
}

enum VercelGatewayParser {
    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        guard let balance = JSONFlex.number(root["balance"]) else { throw ProviderError.parse }
        let window = QuotaWindow(
            id: "credits",
            kind: .pool,
            title: "Credits",
            usedPercent: 0,
            resetsAt: nil,
            amount: QuotaAmount(used: JSONFlex.number(root["total_used"]), remaining: balance, unit: "usd"),
            metered: false
        )
        return QuotaSnapshot(provider: .vercelGateway, usedPercent: 0, resetsAt: nil, fetchedAt: fetchedAt, primaryTitle: window.title, windows: [window])
    }
}
