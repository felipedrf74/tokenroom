import Foundation
import Synchronization

struct DevinClient: ProviderClient {
    let provider = Provider.devin
    static let defaultServer = URL(string: "https://server.codeium.com")!
    static let statusPath = "exa.seat_management_pb.SeatManagementService/GetUserStatus"
    static let maxRefusedFingerprints = 32
    static let refusedTTL: TimeInterval = 30 * 60

    var loadCredentials: @Sendable () -> [DevinCredentials.Credential] = { DevinCredentials.all() }

    private struct RefusedEntry: Sendable {
        var refusedAt: Date
        var sequence: UInt64
    }

    private struct RefusedStore: Sendable {
        var generation: UInt64 = 0
        var fingerprints: [String: RefusedEntry] = [:]
        var sequence: UInt64 = 0

        mutating func reset(generation: UInt64 = 0) {
            self.generation = generation
            fingerprints.removeAll()
        }

        mutating func sync(generation: UInt64) {
            if self.generation != generation {
                reset(generation: generation)
            }
        }

        mutating func contains(_ fingerprint: String, generation: UInt64, now: Date) -> Bool {
            sync(generation: generation)
            guard let entry = fingerprints[fingerprint] else { return false }
            let age = now.timeIntervalSince(entry.refusedAt)
            guard age >= 0, age < DevinClient.refusedTTL else {
                fingerprints.removeValue(forKey: fingerprint)
                return false
            }
            return true
        }

        mutating func insert(_ fingerprint: String, generation: UInt64, now: Date) {
            sync(generation: generation)
            sequence &+= 1
            fingerprints[fingerprint] = RefusedEntry(refusedAt: now, sequence: sequence)
            if fingerprints.count > DevinClient.maxRefusedFingerprints,
               let oldest = fingerprints.min(by: { $0.value.sequence < $1.value.sequence })?.key {
                fingerprints.removeValue(forKey: oldest)
            }
        }

        mutating func remove(_ fingerprint: String, generation: UInt64) {
            sync(generation: generation)
            fingerprints.removeValue(forKey: fingerprint)
        }
    }

    private static let refused = Mutex(RefusedStore())

    static func resetRefusedCredentials() {
        refused.withLock { $0.reset(generation: TokenroomHTTP.sessionGeneration) }
    }

    private static func fingerprint(_ credential: DevinCredentials.Credential) -> String {
        TokenroomHTTP.sha256Hex(credential.apiKey + "\0" + credential.server.absoluteString)
    }

    func credentialsChanged() {
        Self.resetRefusedCredentials()
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let load = loadCredentials
        let credentials = await BlockingIO.run { load() }
        guard !credentials.isEmpty else {
            return .failure(.signedOut(provider.signInHint))
        }
        let generation = TokenroomHTTP.sessionGeneration
        let now = Date()
        var preferred: [DevinCredentials.Credential] = []
        var fallback: [DevinCredentials.Credential] = []
        for credential in credentials {
            let digest = Self.fingerprint(credential)
            if Self.refused.withLock({ $0.contains(digest, generation: generation, now: now) }) {
                fallback.append(credential)
            } else {
                preferred.append(credential)
            }
        }
        let ordered = preferred + fallback
        var failure = ProviderError.expired(provider.expiredHint)
        for credential in ordered {
            let digest = Self.fingerprint(credential)
            do {
                let data = try await TokenroomHTTP.post(
                    credential.server.appendingPathComponent(Self.statusPath),
                    token: nil,
                    headers: ["Connect-Protocol-Version": "1"],
                    body: DevinParser.requestBody(apiKey: credential.apiKey),
                    provider: provider
                )
                let snapshot = try DevinParser.snapshot(from: data)
                Self.refused.withLock { $0.remove(digest, generation: generation) }
                return .success(snapshot)
            } catch ProviderError.expired(let hint) {
                Self.refused.withLock { $0.insert(digest, generation: generation, now: now) }
                failure = .expired(hint)
            } catch let error as ProviderError {
                return .failure(error)
            } catch {
                return .failure(.unreachable)
            }
        }
        return .failure(failure)
    }
}

enum DevinParser {
    static func requestBody(apiKey: String) -> Data {
        let metadata: [String: String] = [
            "apiKey": apiKey,
            "ideName": "devin",
            "ideVersion": "1.108.2",
            "extensionName": "devin",
            "extensionVersion": "1.108.2",
            "locale": "en",
        ]
        return (try? JSONSerialization.data(withJSONObject: ["metadata": metadata], options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        guard let plan = JSONFlex.dictionary(JSONFlex.dictionary(root["userStatus"])?["planStatus"]) else {
            throw ProviderError.parse
        }
        let info = JSONFlex.dictionary(plan["planInfo"])
        let hidesDaily = (info?["hideDailyQuota"] as? Bool) == true
        let weekly = try reading(plan, percent: "weeklyQuotaRemainingPercent", reset: "weeklyQuotaResetAtUnix")
        let daily = try reading(plan, percent: "dailyQuotaRemainingPercent", reset: "dailyQuotaResetAtUnix")

        var windows: [QuotaWindow] = []
        if let weekly {
            windows.append(QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: weekly.used, resetsAt: weekly.reset, windowSeconds: 7 * 86_400))
        }
        if let daily {
            if weekly == nil, hidesDaily {
                windows.append(QuotaWindow(id: "usage", kind: .pool, title: "Usage", usedPercent: daily.used, resetsAt: daily.reset))
            } else if !hidesDaily {
                windows.append(QuotaWindow(id: "daily", kind: .daily, title: "Today", usedPercent: daily.used, resetsAt: daily.reset, windowSeconds: 86_400))
            }
        }
        guard !windows.isEmpty else {
            let knownKeys: Set<String> = [
                "planInfo",
                "overageBalanceMicros",
                "weeklyQuotaRemainingPercent",
                "weeklyQuotaResetAtUnix",
                "dailyQuotaRemainingPercent",
                "dailyQuotaResetAtUnix",
            ]
            let expectsQuota = JSONFlex.string(info?["billingStrategy"]) == "BILLING_STRATEGY_QUOTA"
            if JSONFlex.showsUse(in: plan, known: knownKeys) || expectsQuota {
                throw ProviderError.parse
            }
            throw ProviderError.notEntitled("Devin didn't report usage limits for this plan.")
        }
        let overage = JSONFlex.number(plan["overageBalanceMicros"]).map { $0 / 1_000_000 }
        return try .headlined(
            by: windows,
            provider: .devin,
            fetchedAt: fetchedAt,
            planLabel: JSONFlex.string(info?["planName"]).flatMap { $0.isEmpty ? nil : $0 },
            extra: overage.flatMap { $0 > 0 ? ExtraUsage(title: "Overage balance", amount: QuotaAmount(remaining: $0, unit: "usd")) : nil }
        )
    }

    static func reading(_ plan: [String: Any], percent: String, reset: String) throws -> (used: Double, reset: Date?)? {
        let rawReset = plan[reset]
        let resetsAt = JSONFlex.date(rawReset)
        let isEmptyReset = JSONFlex.number(rawReset) == 0 || JSONFlex.string(rawReset) == ""
        if let rawReset, !(rawReset is NSNull), !isEmptyReset, resetsAt == nil {
            throw ProviderError.parse
        }
        if let raw = plan[percent], !(raw is NSNull) {
            guard let remaining = JSONFlex.number(raw) else { throw ProviderError.parse }
            return (JSONFlex.clampPercent(100 - remaining), resetsAt)
        }
        return resetsAt.map { (100, $0) }
    }
}

enum DevinCredentials {
    struct Credential: Equatable {
        var apiKey: String
        var server: URL
    }

    static var cliCredentials: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/devin/credentials.toml")
    }

    static var appDatabases: [URL] {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return ["Devin", "Windsurf", "Windsurf - Next"].map {
            support.appendingPathComponent("\($0)/User/globalStorage/state.vscdb")
        }
    }

    static func all(cliCredentials: URL = DevinCredentials.cliCredentials, appDatabases: [URL] = DevinCredentials.appDatabases) -> [Credential] {
        var found: [Credential] = []
        if let text = try? String(contentsOf: cliCredentials, encoding: .utf8) {
            let values = tomlStrings(text)
            if let key = values["windsurf_api_key"], !key.isEmpty {
                let server = values["api_server_url"].flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
                found.append(Credential(apiKey: key, server: server ?? DevinClient.defaultServer))
            }
        }
        for database in appDatabases {
            guard let raw = LocalSources.vscodeState("windsurfAuthStatus", database: database),
                  let object = try? JSONFlex.object(from: Data(raw.utf8)),
                  let key = JSONFlex.string(object["apiKey"]), !key.isEmpty,
                  !found.contains(where: { $0.apiKey == key })
            else { continue }
            found.append(Credential(apiKey: key, server: DevinClient.defaultServer))
        }
        return found
    }

    static func sessionStamp() -> String? {
        guard !all().isEmpty else { return nil }
        let stamps = ([cliCredentials] + appDatabases.flatMap { [$0, URL(fileURLWithPath: $0.path + "-wal")] })
            .compactMap(LocalSources.fileStamp)
        return stamps.isEmpty ? nil : stamps.joined(separator: "|")
    }

    static func tomlStrings(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { break }
            guard let equals = trimmed.firstIndex(of: "="), !trimmed.hasPrefix("#") else { continue }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            var value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }
}
