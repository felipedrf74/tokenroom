import Foundation

struct RelayEnvelope: Codable, Equatable, Sendable {
    static let version = 1

    var v: Int = RelayEnvelope.version
    var minReader: Int = 1
    var producer: String
    var appVersion: String
    var checkedAt: Date
    var providers: [RelayProvider]
    var live: RelayLive?
    var sharedXSource: String? = nil

    var usageProviders: [RelayProvider] {
        XSubscription.presenting(providers, using: sharedXSource.flatMap(Provider.init(rawValue:)), provider: \.self)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    func encoded() throws -> Data {
        let rounded = roundingTimestamps()
        if let data = try? Self.encoder.encode(rounded) {
            return data
        }
        var filtered = rounded
        filtered.providers = rounded.providers.filter { (try? Self.encoder.encode($0)) != nil }
        return try Self.encoder.encode(filtered)
    }

    private func roundingTimestamps() -> RelayEnvelope {
        var copy = self
        copy.checkedAt = Self.wholeSecond(checkedAt)
        copy.providers = providers.map { provider in
            var provider = provider
            provider.checkedAt = provider.checkedAt.map(Self.wholeSecond)
            provider.fetchedAt = provider.fetchedAt.map(Self.wholeSecond)
            provider.windows = provider.windows.map { window in
                var window = window
                window.resetsAt = window.resetsAt.map(Self.wholeSecond)
                window.startsAt = window.startsAt.map(Self.wholeSecond)
                if var pace = window.pace {
                    pace.runsOutAt = pace.runsOutAt.map(Self.wholeSecond)
                    window.pace = pace
                }
                return window
            }
            return provider
        }
        return copy
    }

    private static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded())
    }

    static func decode(_ data: Data) throws -> RelayEnvelope {
        try decoder.decode(RelayEnvelope.self, from: data)
    }

    var isReadable: Bool {
        minReader <= Self.version
    }

    static func read(_ data: Data) -> (envelope: RelayEnvelope?, needsNewerApp: Bool) {
        if let decoded = try? decode(data) {
            return decoded.isReadable ? (decoded, false) : (nil, true)
        }
        struct Gate: Decodable { var minReader: Int? }
        let minReader = (try? decoder.decode(Gate.self, from: data))?.minReader ?? 1
        return (nil, minReader > version)
    }

    var materialHash: Int {
        var hasher = Hasher()
        hasher.combine(sharedXSource)
        for provider in providers {
            hasher.combine(provider.sharedXConnections)
            hasher.combine(provider.id)
            hasher.combine(provider.state)
            hasher.combine(provider.plan)
            hasher.combine(provider.banked?.available)
            hasher.combine(provider.banked?.expiries.first)
            hasher.combine(provider.extra?.isEnabled)
            Self.combine(provider.extra?.amount, into: &hasher)
            for window in provider.windows {
                hasher.combine(window.id)
                hasher.combine(Int(exactly: window.used.rounded()))
                hasher.combine(window.resetsAt.flatMap { Int(exactly: ($0.timeIntervalSince1970 / 60).rounded()) })
                Self.combine(window.amount, into: &hasher)
            }
        }
        return hasher.finalize()
    }

    static let runOutStep: TimeInterval = 3_600

    var runOuts: [String: Date] {
        var runOuts: [String: Date] = [:]
        for provider in providers {
            for window in provider.windows {
                guard let pace = window.pace else { continue }
                let end = window.resetsAt ?? .distantFuture
                runOuts[provider.id + "/" + window.id] = min(pace.runsOutAt ?? end, end)
            }
        }
        return runOuts
    }

    private static func combine(_ amount: QuotaAmount?, into hasher: inout Hasher) {
        hasher.combine(amount?.unit)
        guard let amount else { return }
        let scale: Double = amount.unit == "usd" || amount.unit == "cny" ? 100 : 10
        for value in [amount.used, amount.limit, amount.remaining] {
            hasher.combine(value.map { ($0 * scale).rounded() })
        }
    }
}

struct RelayProvider: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var shortName: String
    var monogram: String
    var tint: String
    var state: String
    var message: String?
    var checkedAt: Date?
    var fetchedAt: Date?
    var plan: String?
    var primaryWindowID: String?
    var windows: [RelayWindow]
    var banked: BankedResets? = nil
    var extra: ExtraUsage? = nil
    var category: String? = nil
    var sharedXConnections: [String]? = nil
    var staleOnlyFromClock: Bool? = nil

    var primaryWindow: RelayWindow? {
        windows.first { $0.id == primaryWindowID } ?? windows.first
    }

    func effectiveCheckedAt(for window: RelayWindow) -> Date? {
        guard let observed = window.observedAt,
              observed.timeIntervalSince1970.isFinite, observed.timeIntervalSince1970 > 0,
              observed < Date.distantFuture else { return checkedAt ?? fetchedAt }
        return observed
    }
}

struct RelayWindow: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var kind: String
    var title: String
    var used: Double
    var resetsAt: Date?
    var periodSec: Double? = nil
    var startsAt: Date? = nil
    var amount: QuotaAmount? = nil
    var metered: Bool? = nil
    var pace: RelayPace? = nil
    var observedAt: Date? = nil
    var observationSource: String? = nil
    var days: DailySpend? = nil
    var parts: UsageParts? = nil
}

struct RelayPace: Codable, Equatable, Sendable {
    var runsOutAt: Date?
}
