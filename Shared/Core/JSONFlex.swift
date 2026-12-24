import Foundation

enum JSONFlex {
    private final class ISOBox: @unchecked Sendable {
        private let lock = NSLock()
        private let fractional: ISO8601DateFormatter
        private let basic: ISO8601DateFormatter

        private let day: ISO8601DateFormatter

        init() {
            let day = ISO8601DateFormatter()
            day.formatOptions = [.withFullDate]
            self.day = day
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = fractional
            let basic = ISO8601DateFormatter()
            basic.formatOptions = [.withInternetDateTime]
            self.basic = basic
        }

        func date(from string: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }
            if let date = fractional.date(from: string) ?? basic.date(from: string) {
                return date
            }
            return string.count == 10 ? day.date(from: string) : nil
        }
    }

    private static let iso = ISOBox()

    static func object(from data: Data) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: data)
        guard let object = raw as? [String: Any] else {
            throw ProviderError.parse
        }
        return object
    }

    static func number(_ value: Any?) -> Double? {
        let parsed: Double?
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            parsed = number.doubleValue
        case let value as Double:
            parsed = value
        case let value as Int:
            parsed = Double(value)
        case let value as String:
            parsed = Double(value)
        default:
            parsed = nil
        }
        guard let parsed, parsed.isFinite else { return nil }
        return parsed
    }

    static func int(_ value: Any?) -> Int? {
        number(value).flatMap { Int(exactly: $0) }
    }

    static func string(_ value: Any?) -> String? {
        value as? String
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    static func cent(_ value: Any?) -> Double? {
        guard let decoded = number(value) ?? dictionary(value).flatMap({ number($0["val"]) }),
              decoded.isFinite
        else { return nil }
        return decoded
    }

    private static let usageWords: Set<String> = [
        "usage", "used", "percent", "percentage", "pct", "ratio", "utilization", "utilized", "spend", "spending", "spent",
        "consumed", "consumption", "quota", "remaining",
    ]

    private static let boundaryWords: Set<String> = [
        "limit", "limits", "alert", "alerts", "threshold", "thresholds", "reset", "resets",
    ]

    private static func words(_ key: String) -> Set<String> {
        Set(key.matches(of: /[A-Z]+(?![a-z])|[A-Z]?[a-z]+/).map { $0.output.lowercased() })
    }

    static func isBoundary(_ key: String) -> Bool {
        !words(key).isDisjoint(with: boundaryWords)
    }

    static func showsUse(in object: [String: Any], known: Set<String> = []) -> Bool {
        object.contains { key, value in
            guard !known.contains(key), !isBoundary(key), !words(key).isDisjoint(with: usageWords) else { return false }
            if let amount = cent(value) { return amount > 0 }
            let nested = dictionary(value).map { [$0] } ?? array(value)?.compactMap(dictionary) ?? []
            return nested.contains { showsUse(in: $0) }
        }
    }

    static func date(_ value: Any?) -> Date? {
        if let number = number(value) {
            if number > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: number / 1000)
            }
            if number > 1_000_000_000 {
                return Date(timeIntervalSince1970: number)
            }
        }
        guard let string = string(value), !string.isEmpty else { return nil }
        if let millis = Double(string), millis.isFinite, millis > 1_000_000_000 {
            return date(millis)
        }
        return parseISO(string)
    }

    static func parseISO(_ string: String) -> Date? {
        iso.date(from: string)
    }

    static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(100, max(0, value))
    }
}
