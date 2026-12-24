import Foundation

enum WindowKind: String, Codable, Sendable {
    case weekly
    case session
    case daily
    case monthly
    case billingCycle
    case pool

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = WindowKind(rawValue: raw) ?? .pool
    }
}

struct QuotaWindow: Equatable, Codable, Sendable, Identifiable {
    var id: String
    var kind: WindowKind
    var title: String
    var usedPercent: Double
    var resetsAt: Date?
    var windowSeconds: Double? = nil
    var startsAt: Date? = nil
    var amount: QuotaAmount? = nil
    var metered: Bool? = nil
    var observedAt: Date? = nil
    var observationSource: String? = nil
    var days: DailySpend? = nil
    var parts: UsageParts? = nil

    mutating func applyObservation(used: Double, reset: Date?, at: Date, source: String, fetchedAt: Date) -> Bool {
        guard at > (observedAt ?? fetchedAt) else { return false }
        if let reset {
            if resetsAt != reset { startsAt = nil }
            if let known = resetsAt, abs(known.timeIntervalSince(reset)) > UsageHistory.resetJitter { parts = nil }
            resetsAt = reset
        } else if let end = resetsAt, end <= at {
            startsAt = nil
            parts = nil
            resetsAt = nil
        }
        usedPercent = used
        observedAt = at
        observationSource = source
        return true
    }

    var isMetered: Bool {
        metered ?? true
    }
}

struct QuotaSnapshot: Equatable, Codable, Sendable {
    var provider: Provider
    var usedPercent: Double
    var resetsAt: Date?
    var fetchedAt: Date
    var primaryTitle: String
    var windows: [QuotaWindow]
    var planLabel: String? = nil
    var banked: BankedResets? = nil
    var extra: ExtraUsage? = nil
    var source: String? = nil

    var remainingPercent: Double {
        max(0, min(100, 100 - usedPercent))
    }

    static func headlined(
        by windows: [QuotaWindow],
        provider: Provider,
        fetchedAt: Date,
        planLabel: String? = nil,
        extra: ExtraUsage? = nil
    ) throws -> QuotaSnapshot {
        guard let primary = windows.first else { throw ProviderError.parse }
        return QuotaSnapshot(
            provider: provider,
            usedPercent: primary.usedPercent,
            resetsAt: primary.resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: primary.title,
            windows: windows,
            planLabel: planLabel,
            extra: extra
        )
    }
}

struct QuotaAmount: Equatable, Codable, Sendable {
    var used: Double? = nil
    var limit: Double? = nil
    var remaining: Double? = nil
    var unit: String
    var isBudget: Bool? = nil

    var remainingOrComputed: Double? {
        remaining ?? limit.flatMap { limit in used.map { limit - $0 } }
    }
}

struct BankedResets: Equatable, Codable, Sendable {
    var available: Int
    var expiries: [Date] = []

    func nextExpiry(after now: Date = .now) -> Date? {
        expiries.filter { $0 > now }.min()
    }

    func current(at now: Date, measuredAt: Date?) -> BankedResets? {
        let lapsed = expiries.filter { expiry in
            expiry <= now && measuredAt.map { expiry > $0 } ?? true
        }.count
        let left = max(available - lapsed, 0)
        guard left > 0 else { return nil }
        return BankedResets(available: left, expiries: expiries.filter { $0 > now })
    }
}

extension QuotaSnapshot {
    func availableBanked(at now: Date) -> BankedResets? {
        banked?.current(at: now, measuredAt: fetchedAt)
    }
}

extension RelayProvider {
    func availableBanked(at now: Date) -> BankedResets? {
        banked?.current(at: now, measuredAt: fetchedAt)
    }
}

struct ExtraUsage: Equatable, Codable, Sendable {
    var title: String
    var amount: QuotaAmount
    var isEnabled: Bool = true
}

enum ProviderError: Error, Equatable, Sendable {
    case signedOut(String)
    case expired(String)
    case notEntitled(String)
    case rateLimited(until: Date?)
    case unreachable
    case parse
    case noActiveLimit
}

enum ProviderStatus: Equatable, Sendable {
    case loading
    case live(QuotaSnapshot)
    case stale(QuotaSnapshot)
    case signedOut(String)
    case expired(String, cached: QuotaSnapshot?)
    case notEntitled(String)
    case rateLimited(until: Date, cached: QuotaSnapshot?)
    case unreachable(cached: QuotaSnapshot?)
    case unreadable(cached: QuotaSnapshot?)

    var snapshot: QuotaSnapshot? {
        switch self {
        case .live(let snapshot), .stale(let snapshot):
            snapshot
        case .unreachable(let cached), .unreadable(let cached), .expired(_, let cached), .rateLimited(_, let cached):
            cached
        default:
            nil
        }
    }

    var isStale: Bool {
        switch self {
        case .stale, .unreachable(cached: .some), .unreadable(cached: .some), .expired(_, cached: .some), .rateLimited(_, cached: .some):
            true
        default:
            false
        }
    }
}

enum WindowIdentity {
    static func devinTwin(provider: String, windowID: String) -> String? {
        guard provider == Provider.devin.rawValue else { return nil }
        return ["weekly": "usage", "usage": "weekly"][windowID]
    }

    static func slug(_ name: String) -> String {
        var result = ""
        var lastWasDash = false
        for scalar in name.lowercased().unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !result.isEmpty && !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        if result.hasSuffix("-") {
            result.removeLast()
        }
        return result
    }

    static func claudeLimitID(modelName: String, fallbackIndex: Int) -> String {
        let base = slug(modelName)
        return "limit-\(base.isEmpty ? "\(fallbackIndex)" : base)"
    }

    static func openAIExtraID(limitName: String, weekly: Bool, fallbackIndex: Int) -> String {
        let base = slug(limitName)
        let stem = "extra-\(base.isEmpty ? "\(fallbackIndex)" : base)"
        return weekly ? "\(stem)-weekly" : stem
    }

    static func uniqueID(_ base: String, suffix: String = "", used: inout Set<String>) -> String {
        let primary = base + suffix
        if used.insert(primary).inserted {
            return primary
        }
        var number = 2
        while true {
            let candidate = "\(base)-\(number)\(suffix)"
            if used.insert(candidate).inserted {
                return candidate
            }
            number += 1
        }
    }

    static func isLegacyPositional(provider: String, windowID: String) -> Bool {
        if provider == Provider.claude.rawValue, windowID.hasPrefix("limit-") {
            let rest = windowID.dropFirst("limit-".count)
            return !rest.isEmpty && rest.allSatisfy { $0.isASCII && $0.isNumber }
        }
        if provider == Provider.openai.rawValue, windowID.hasPrefix("extra-") {
            let rest = windowID.dropFirst("extra-".count)
            let core = rest.hasSuffix("-weekly") ? rest.dropLast("-weekly".count) : rest
            return !core.isEmpty && core.allSatisfy { $0.isASCII && $0.isNumber }
        }
        return false
    }

    static func isNamedDynamic(provider: String, windowID: String) -> Bool {
        guard !isLegacyPositional(provider: provider, windowID: windowID) else { return false }
        if provider == Provider.claude.rawValue {
            return windowID.hasPrefix("limit-")
        }
        if provider == Provider.openai.rawValue {
            return windowID.hasPrefix("extra-")
        }
        return false
    }

    static func renamed(provider: String, windowID: String, title: String, in windows: [RelayWindow]) -> RelayWindow? {
        guard isLegacyPositional(provider: provider, windowID: windowID) else { return nil }
        let isWeekly = windowID.hasSuffix("-weekly")
        let named = windows.filter {
            isNamedDynamic(provider: provider, windowID: $0.id) && $0.displayTitle == title
                && (provider != Provider.openai.rawValue || $0.id.hasSuffix("-weekly") == isWeekly)
        }
        return named.count == 1 ? named[0] : nil
    }

    static func migratedID(provider: String, window: RelayWindow) -> String? {
        guard isLegacyPositional(provider: provider, windowID: window.id) else { return nil }
        if provider == Provider.claude.rawValue {
            let suffix = " weekly"
            let model = window.title.hasSuffix(suffix) ? String(window.title.dropLast(suffix.count)) : window.title
            let base = slug(model)
            guard !base.isEmpty else { return nil }
            return "limit-\(base)"
        }
        if provider == Provider.openai.rawValue {
            let base = slug(window.title)
            guard !base.isEmpty else { return nil }
            let weekly = window.id.hasSuffix("-weekly") || window.windowKind == .weekly
            return weekly ? "extra-\(base)-weekly" : "extra-\(base)"
        }
        return nil
    }
}
