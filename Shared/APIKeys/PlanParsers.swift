import Foundation

enum ClaudeParser {
    private static let week: Double = 7 * 86_400

    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        guard let weekly = JSONFlex.dictionary(root["seven_day"]),
              let weeklyUsed = JSONFlex.number(weekly["utilization"])
        else {
            throw ProviderError.parse
        }
        let used = JSONFlex.clampPercent(weeklyUsed)
        let resetsAt = JSONFlex.date(weekly["resets_at"])
        let breakdown = JSONFlex.dictionary(root["seven_day_breakdown"])
        let weekStart = JSONFlex.date(breakdown?["window_started_at"])

        var windows = [
            QuotaWindow(
                id: "weekly",
                kind: .weekly,
                title: "Weekly",
                usedPercent: used,
                resetsAt: resetsAt,
                windowSeconds: week,
                startsAt: weekStart,
                parts: surfaces(from: breakdown)
            ),
        ]

        let limits = JSONFlex.array(root["limits"]) ?? []
        let session = JSONFlex.dictionary(root["five_hour"])
        let sessionLimit = limits.compactMap(JSONFlex.dictionary).first {
            JSONFlex.string($0["kind"]) == "five_hour" && JSONFlex.dictionary($0["scope"]) == nil
        }
        let active = session?["is_active"] as? Bool != false && sessionLimit?["is_active"] as? Bool != false
        let sessionUsed = JSONFlex.number(sessionLimit?["percent"]) ?? JSONFlex.number(session?["utilization"])
        let sessionReset = JSONFlex.date(sessionLimit?["resets_at"]) ?? JSONFlex.date(session?["resets_at"])
        let explicitlyActive = sessionLimit?["is_active"] as? Bool == true || session?["is_active"] as? Bool == true
        if active, let sessionUsed, sessionUsed > 0 || sessionReset != nil || explicitlyActive {
            windows.append(
                QuotaWindow(
                    id: "session",
                    kind: .session,
                    title: "Session",
                    usedPercent: JSONFlex.clampPercent(sessionUsed),
                    resetsAt: sessionReset,
                    windowSeconds: 5 * 3_600
                )
            )
        }

        for (key, title) in [("seven_day_opus", "Opus weekly"), ("seven_day_sonnet", "Sonnet weekly")] {
            if let object = JSONFlex.dictionary(root[key]), let percent = JSONFlex.number(object["utilization"]) {
                windows.append(
                    QuotaWindow(
                        id: key,
                        kind: .weekly,
                        title: title,
                        usedPercent: JSONFlex.clampPercent(percent),
                        resetsAt: JSONFlex.date(object["resets_at"]),
                        windowSeconds: week
                    )
                )
            }
        }

        var usedIDs = Set(windows.map(\.id))
        for (index, item) in limits.enumerated() {
            guard let limit = JSONFlex.dictionary(item),
                  (limit["is_active"] as? Bool) != false,
                  let model = JSONFlex.dictionary(JSONFlex.dictionary(limit["scope"])?["model"]),
                  let name = JSONFlex.string(model["display_name"]), !name.isEmpty,
                  let percent = JSONFlex.number(limit["percent"])
            else { continue }
            let title = "\(name) weekly"
            guard !windows.contains(where: { $0.title == title }) else { continue }
            let id = WindowIdentity.uniqueID(
                WindowIdentity.claudeLimitID(modelName: name, fallbackIndex: index),
                used: &usedIDs
            )
            windows.append(
                QuotaWindow(
                    id: id,
                    kind: .weekly,
                    title: title,
                    usedPercent: JSONFlex.clampPercent(percent),
                    resetsAt: JSONFlex.date(limit["resets_at"]),
                    windowSeconds: week
                )
            )
        }

        return QuotaSnapshot(
            provider: .claude,
            usedPercent: used,
            resetsAt: resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: "Weekly",
            windows: windows,
            banked: banked(from: JSONFlex.dictionary(root["cedar_ember"]), after: fetchedAt),
            extra: extraUsage(from: JSONFlex.dictionary(root["extra_usage"]))
        )
    }

    private static func surfaces(from breakdown: [String: Any]?) -> UsageParts? {
        let rows = (JSONFlex.array(breakdown?["rows"]) ?? []).compactMap(JSONFlex.dictionary)
        return UsageParts(kind: .surfaces, items: rows.compactMap { row in
            JSONFlex.number(row["percent"]).map { (JSONFlex.string(row["display_name"]), JSONFlex.clampPercent($0)) }
        })
    }

    private static func banked(from object: [String: Any]?, after now: Date) -> BankedResets? {
        guard let object, (object["eligible"] as? Bool) == true else { return nil }
        var available = 0
        var expiries: [Date] = []
        for item in JSONFlex.array(object["grants"]) ?? [] {
            guard let grant = JSONFlex.dictionary(item),
                  let left = JSONFlex.int(grant["resets_left"]), (1...100).contains(left)
            else { continue }
            let ends = JSONFlex.date(grant["ends_at"])
            if let ends, ends <= now { continue }
            available += left
            if let ends {
                expiries += Array(repeating: ends, count: left)
            }
        }
        guard available > 0 else { return nil }
        return BankedResets(available: available, expiries: expiries.sorted())
    }

    private static func extraUsage(from object: [String: Any]?) -> ExtraUsage? {
        guard let object, (object["is_enabled"] as? Bool) == true,
              let rawLimit = JSONFlex.number(object["monthly_limit"]), rawLimit > 0,
              let rawUsed = JSONFlex.number(object["used_credits"])
        else { return nil }
        let places: Double
        if let rawPlaces = object["decimal_places"], !(rawPlaces is NSNull) {
            guard let parsed = JSONFlex.number(rawPlaces) else { return nil }
            places = parsed
        } else {
            places = 0
        }
        let scale = pow(10, places)
        guard scale.isFinite, scale > 0 else { return nil }
        let used = rawUsed / scale
        let limit = rawLimit / scale
        guard used.isFinite, limit.isFinite else { return nil }
        return ExtraUsage(
            title: "Extra usage",
            amount: QuotaAmount(used: used, limit: limit, remaining: max(limit - used, 0), unit: (JSONFlex.string(object["currency"]) ?? "usd").lowercased())
        )
    }
}

enum OpenAIParser {
    static func windowKind(seconds: Double) -> WindowKind {
        if seconds >= 6 * 24 * 60 * 60 { return .weekly }
        if seconds > 0, seconds <= 5 * 3_600 { return .session }
        return .pool
    }

    static func isActive(_ active: Bool?, seconds: Double, used: Double, reset: Date?) -> Bool {
        active ?? (windowKind(seconds: seconds) != .session || used > 0 || reset != nil)
    }

    private static func reserveExtraStem(_ base: String, used: inout Set<String>) -> String {
        var candidate = base
        var number = 2
        while used.contains(candidate) || used.contains("\(candidate)-weekly") {
            candidate = "\(base)-\(number)"
            number += 1
        }
        used.insert(candidate)
        used.insert("\(candidate)-weekly")
        return candidate
    }

    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        let rateLimit = JSONFlex.dictionary(root["rate_limit"]) ?? [:]
        let primary = window(from: JSONFlex.dictionary(rateLimit["primary_window"]), fetchedAt: fetchedAt)
        let secondary = window(from: JSONFlex.dictionary(rateLimit["secondary_window"]), fetchedAt: fetchedAt)

        let candidates = [primary, secondary].compactMap { $0 }
        var windows: [QuotaWindow] = []
        if let weekly = candidates.first(where: { $0.kind == .weekly }) {
            windows.append(makeWindow(weekly, id: "weekly", title: "Weekly"))
        }
        if let session = candidates.first(where: { $0.kind == .session }) {
            windows.append(makeWindow(session, id: "session", title: "Session"))
        }
        if windows.isEmpty, let usage = secondary ?? primary {
            windows.append(makeWindow(usage, id: "usage", title: "Usage"))
        }
        if let review = window(from: JSONFlex.dictionary(JSONFlex.dictionary(root["code_review_rate_limit"])?["primary_window"]), fetchedAt: fetchedAt) {
            windows.append(makeWindow(review, id: "code-review", title: "Code review"))
        }

        if let extras = JSONFlex.array(root["additional_rate_limits"]) {
            var usedIDs = Set(windows.map(\.id))
            for (index, extra) in extras.enumerated() {
                guard let object = JSONFlex.dictionary(extra) else { continue }
                let name = JSONFlex.string(object["limit_name"]) ?? "Extra"
                let baseStem = WindowIdentity.openAIExtraID(limitName: name, weekly: false, fallbackIndex: index)
                let stem = reserveExtraStem(baseStem, used: &usedIDs)
                let nested = JSONFlex.dictionary(object["rate_limit"]) ?? [:]
                let parts = [
                    window(from: JSONFlex.dictionary(nested["secondary_window"]), fetchedAt: fetchedAt),
                    window(from: JSONFlex.dictionary(nested["primary_window"]), fetchedAt: fetchedAt),
                ].compactMap { $0 }.filter { $0.used >= 1 }
                let weekly = parts.first { $0.kind == .weekly }
                if let weekly {
                    windows.append(makeWindow(weekly, id: "\(stem)-weekly", title: name))
                }
                if let used = parts.first(where: { $0.kind == .session }) ?? (weekly == nil ? parts.first : nil) {
                    windows.append(makeWindow(used, id: stem, title: name))
                }
            }
        }

        guard let headline = windows.first else {
            let limits = [rateLimit["primary_window"], rateLimit["secondary_window"]].compactMap { $0 }.filter { !($0 is NSNull) }
            if !limits.isEmpty, limits.allSatisfy({ limit in
                guard let object = JSONFlex.dictionary(limit) else { return false }
                return object["is_active"] as? Bool == false || parsedWindow(from: object, fetchedAt: fetchedAt) != nil
            }) {
                throw ProviderError.noActiveLimit
            }
            throw ProviderError.parse
        }

        if let spend = spendWindow(from: JSONFlex.dictionary(JSONFlex.dictionary(root["spend_control"])?["individual_limit"])) {
            windows.append(spend)
        }

        return QuotaSnapshot(
            provider: .openai,
            usedPercent: headline.usedPercent,
            resetsAt: headline.resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: headline.title,
            windows: windows,
            planLabel: planLabel(JSONFlex.string(root["plan_type"])),
            banked: banked(from: JSONFlex.dictionary(root["rate_limit_reset_credits"])),
            extra: credits(from: JSONFlex.dictionary(root["credits"]))
        )
    }

    static func availableResetExpiries(from data: Data, now: Date = .now) throws -> [Date] {
        let root = try JSONFlex.object(from: data)
        return (JSONFlex.array(root["credits"]) ?? []).compactMap { item -> Date? in
            guard let credit = JSONFlex.dictionary(item),
                  credit["redeemed_at"] == nil || credit["redeemed_at"] is NSNull,
                  credit["redeem_started_at"] == nil || credit["redeem_started_at"] is NSNull,
                  (credit["is_supported_by_plan"] as? Bool) != false,
                  let expires = JSONFlex.date(credit["expires_at"]), expires > now
            else { return nil }
            return expires
        }
        .sorted()
    }

    private struct ParsedWindow {
        var used: Double
        var resetsAt: Date?
        var limitSeconds: Double

        var kind: WindowKind { OpenAIParser.windowKind(seconds: limitSeconds) }
    }

    private static func window(from object: [String: Any]?, fetchedAt: Date) -> ParsedWindow? {
        guard let object, let parsed = parsedWindow(from: object, fetchedAt: fetchedAt),
              isActive(object["is_active"] as? Bool, seconds: parsed.limitSeconds, used: parsed.used, reset: parsed.resetsAt) else { return nil }
        return parsed
    }

    private static func parsedWindow(from object: [String: Any], fetchedAt: Date) -> ParsedWindow? {
        guard let used = JSONFlex.number(object["used_percent"]), used.isFinite else { return nil }
        let remaining = JSONFlex.number(object["remaining_percent"]).flatMap { $0.isFinite ? $0 : nil }
        let percent = remaining.map { JSONFlex.clampPercent(100 - $0) } ?? JSONFlex.clampPercent(used)
        let seconds = JSONFlex.number(object["limit_window_seconds"]) ?? 0
        let reset = JSONFlex.date(object["reset_at"]) ?? JSONFlex.number(object["reset_after_seconds"]).flatMap {
            $0.isFinite && $0 > 0 && $0 <= seconds ? fetchedAt.addingTimeInterval($0) : nil
        }
        guard seconds.isFinite else { return nil }
        return ParsedWindow(used: percent, resetsAt: reset, limitSeconds: seconds)
    }

    private static func makeWindow(_ parsed: ParsedWindow, id: String, title: String) -> QuotaWindow {
        QuotaWindow(
            id: id,
            kind: parsed.kind,
            title: title,
            usedPercent: parsed.used,
            resetsAt: parsed.resetsAt,
            windowSeconds: parsed.limitSeconds > 0 ? parsed.limitSeconds : nil
        )
    }

    private static func spendWindow(from object: [String: Any]?) -> QuotaWindow? {
        guard let object else { return nil }
        let limit = JSONFlex.number(object["limit"])
        let used = JSONFlex.number(object["used"])
        let percent: Double
        if let remaining = JSONFlex.number(object["remaining_percent"]) {
            percent = JSONFlex.clampPercent(100 - remaining)
        } else if let limit, limit > 0, let used {
            percent = JSONFlex.clampPercent(used / limit * 100)
        } else {
            return nil
        }
        return QuotaWindow(
            id: "spend",
            kind: .pool,
            title: "Spend limit",
            usedPercent: percent,
            resetsAt: JSONFlex.date(object["resets_at"]),
            amount: QuotaAmount(used: used, limit: limit, unit: "usd")
        )
    }

    private static func credits(from object: [String: Any]?) -> ExtraUsage? {
        guard let object,
              (object["has_credits"] as? Bool) == true,
              (object["unlimited"] as? Bool) != true,
              let balance = JSONFlex.number(object["balance"])
        else { return nil }
        return ExtraUsage(title: "Credits", amount: QuotaAmount(remaining: balance, unit: "credits"))
    }

    private static func banked(from object: [String: Any]?) -> BankedResets? {
        guard let object else { return nil }
        let applicable = object["applicable_available_count"]
        let raw = applicable is NSNull ? object["available_count"] : applicable ?? object["available_count"]
        guard let value = JSONFlex.number(raw), let count = Int(exactly: value), count > 0 else { return nil }
        return BankedResets(available: count)
    }

    private static func planLabel(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

enum GrokParser {
    static func planLabel(fromSettings data: Data) -> String? {
        guard let root = try? JSONFlex.object(from: data),
              let label = JSONFlex.string(root["subscription_tier_display"])?.trimmingCharacters(in: .whitespaces),
              !label.isEmpty
        else { return nil }
        return label
    }

    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        let config = JSONFlex.dictionary(root["config"]) ?? root
        let period = JSONFlex.dictionary(config["currentPeriod"])
        let periodType = JSONFlex.string(period?["type"]) ?? ""
        let isWeekly = periodType.contains("WEEKLY")

        let percent: Double?
        if let rawPercent = config["creditUsagePercent"], !(rawPercent is NSNull) {
            guard let parsed = JSONFlex.number(rawPercent) else { throw ProviderError.parse }
            percent = parsed
        } else {
            percent = nil
        }

        let usedPercent: Double
        if let percent {
            usedPercent = JSONFlex.clampPercent(percent)
        } else {
            let used = try parseCent(config["used"])
            let limit = try parseCent(config["monthlyLimit"])
            if let used, used < 0 {
                throw ProviderError.parse
            }
            if let limit, limit < 0 {
                throw ProviderError.parse
            }
            if let used, let limit, limit > 0 {
                usedPercent = JSONFlex.clampPercent(used / limit * 100)
            } else if let used, used > 0 {
                throw ProviderError.parse
            } else if JSONFlex.showsUse(in: config, known: knownConfigKeys)
                || (period.map { JSONFlex.showsUse(in: $0, known: knownPeriodKeys) } ?? false) {
                throw ProviderError.parse
            } else if period != nil || (config["isUnifiedBillingUser"] as? Bool) == true {
                usedPercent = 0
            } else {
                throw ProviderError.parse
            }
        }

        let resetsAt = JSONFlex.date(period?["end"])
            ?? JSONFlex.date(config["billingPeriodEnd"])
        let title = isWeekly ? "Weekly" : "This cycle"
        let kind: WindowKind = isWeekly ? .weekly : .billingCycle

        var windows = [
            QuotaWindow(
                id: "primary",
                kind: kind,
                title: title,
                usedPercent: usedPercent,
                resetsAt: resetsAt,
                startsAt: JSONFlex.date(period?["start"])
            ),
        ]

        if let cap = JSONFlex.cent(config["onDemandCap"]), cap > 0,
           let used = JSONFlex.cent(config["onDemandUsed"]) {
            let extraPercent = JSONFlex.clampPercent(used / cap * 100)
            windows.append(
                QuotaWindow(
                    id: "on-demand",
                    kind: .pool,
                    title: "Extra",
                    usedPercent: extraPercent,
                    resetsAt: resetsAt
                )
            )
        }

        return QuotaSnapshot(
            provider: .grok,
            usedPercent: usedPercent,
            resetsAt: resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: title,
            windows: windows
        )
    }

    private static let knownConfigKeys: Set<String> = [
        "creditUsagePercent",
        "used",
        "monthlyLimit",
        "currentPeriod",
        "billingPeriodEnd",
        "isUnifiedBillingUser",
        "onDemandCap",
        "onDemandUsed",
        "prepaidBalance",
    ]

    private static let knownPeriodKeys: Set<String> = [
        "type",
        "start",
        "end",
    ]

    private static func parseCent(_ value: Any?) throws -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = JSONFlex.number(value) {
            return number
        }
        guard let dict = JSONFlex.dictionary(value) else {
            throw ProviderError.parse
        }
        if dict.isEmpty {
            return 0
        }
        guard let raw = dict["val"] else {
            throw ProviderError.parse
        }
        if raw is NSNull {
            return nil
        }
        guard let number = JSONFlex.number(raw) else {
            throw ProviderError.parse
        }
        return number
    }
}

enum CursorParser {
    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        let plan = JSONFlex.dictionary(root["planUsage"]) ?? [:]
        let auto = JSONFlex.number(plan["autoPercentUsed"])
        let api = JSONFlex.number(plan["apiPercentUsed"])
        let total = JSONFlex.number(plan["totalPercentUsed"])

        let spendPercent = JSONFlex.number(plan["limit"]).flatMap { limit -> Double? in
            guard limit > 0, let spend = JSONFlex.number(plan["includedSpend"]) ?? JSONFlex.number(plan["totalSpend"]) else { return nil }
            return spend / limit * 100
        }
        guard auto != nil || api != nil || total != nil || spendPercent != nil else {
            throw ProviderError.parse
        }

        let autoPercent = JSONFlex.clampPercent(auto ?? 0)
        let apiPercent = JSONFlex.clampPercent(api ?? 0)
        var used = max(autoPercent, apiPercent)
        if used == 0, let total {
            used = JSONFlex.clampPercent(total)
        }
        if used == 0, let spendPercent {
            used = JSONFlex.clampPercent(spendPercent)
        }

        let resetsAt = JSONFlex.date(root["billingCycleEnd"])
        let startsAt = JSONFlex.date(root["billingCycleStart"])
        // The current-period RPC reports the included allowance in totalPercentUsed
        // for weekly seats. Monthly legacy seats still have separate model buckets.
        if let startsAt, let resetsAt, abs(resetsAt.timeIntervalSince(startsAt) - 7 * 86_400) <= 2 * 3_600 {
            guard let total, total.isFinite else { throw ProviderError.parse }
            return try .headlined(by: [
                QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: JSONFlex.clampPercent(total),
                            resetsAt: resetsAt, startsAt: startsAt),
            ], provider: .cursor, fetchedAt: fetchedAt)
        }
        var windows = [
            QuotaWindow(
                id: "cycle",
                kind: .billingCycle,
                title: "This cycle",
                usedPercent: used,
                resetsAt: resetsAt,
                startsAt: startsAt
            ),
        ]
        if auto != nil {
            windows.append(
                QuotaWindow(
                    id: "cursor-models",
                    kind: .pool,
                    title: "Cursor Models",
                    usedPercent: autoPercent,
                    resetsAt: resetsAt,
                    startsAt: startsAt
                )
            )
        }
        if api != nil {
            windows.append(
                QuotaWindow(
                    id: "other-models",
                    kind: .pool,
                    title: "Other Models",
                    usedPercent: apiPercent,
                    resetsAt: resetsAt,
                    startsAt: startsAt
                )
            )
        }

        return QuotaSnapshot(
            provider: .cursor,
            usedPercent: used,
            resetsAt: resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: "This cycle",
            windows: windows
        )
    }
}

enum GrokBotParser {
    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        if let included = root["hasNonZeroIncludedLimit"] as? Bool, included == false {
            throw ProviderError.notEntitled("Grok Bot isn't on this Cursor plan.")
        }
        guard let usedRaw = JSONFlex.number(root["usagePercent"]) else {
            throw ProviderError.parse
        }
        let used = JSONFlex.clampPercent(usedRaw)
        let resetsAt = JSONFlex.date(root["nextResetTimestampUtc"])
        let plan = JSONFlex.string(root["grokPlanLabel"]).flatMap { $0.isEmpty ? nil : $0 }
        return QuotaSnapshot(
            provider: .grokBot,
            usedPercent: used,
            resetsAt: resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: "Weekly",
            windows: [
                QuotaWindow(
                    id: "weekly",
                    kind: .weekly,
                    title: "Weekly",
                    usedPercent: used,
                    resetsAt: resetsAt,
                    startsAt: JSONFlex.date(root["currentPeriodStart"])
                ),
            ],
            planLabel: plan
        )
    }
}
