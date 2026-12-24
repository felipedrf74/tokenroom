import Foundation
import LocalAuthentication
import Security
import Synchronization

struct AntigravityClient: ProviderClient {
    let provider = Provider.antigravity
    static let minimumVersion = [1, 1, 11]
    static let maxVersionCacheEntries = 16

    private struct VersionKey: Hashable, Sendable {
        var resolvedPath: String
        var stamp: String
    }

    private struct VersionStore: Sendable {
        var entries: [VersionKey: UInt64] = [:]
        var sequence: UInt64 = 0

        mutating func reset() {
            entries.removeAll()
        }

        mutating func isSupported(for key: VersionKey) -> Bool {
            guard entries[key] != nil else { return false }
            sequence &+= 1
            entries[key] = sequence
            return true
        }

        mutating func markSupported(_ key: VersionKey) {
            sequence &+= 1
            entries[key] = sequence
            if entries.count > AntigravityClient.maxVersionCacheEntries,
               let oldest = entries.min(by: { $0.value < $1.value })?.key {
                entries.removeValue(forKey: oldest)
            }
        }
    }

    private static let versionCache = Mutex(VersionStore())

    static func resetVersionCache() {
        versionCache.withLock { $0.reset() }
    }

    var fetchBudget: TimeInterval { 35 }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        await BlockingIO.run { Self.read() }
    }

    private static func isSupportedVersion(_ executable: URL) -> Bool {
        let resolved = executable.resolvingSymlinksInPath()
        let key = LocalSources.fileStamp(resolved).map { VersionKey(resolvedPath: resolved.path, stamp: $0) }
        if let key, versionCache.withLock({ $0.isSupported(for: key) }) {
            return true
        }
        let versionOutput = BlockingIO.runProcess(executable, arguments: ["--version"], timeout: 5)
        let supported = versionOutput.succeeded
            && LocalSources.semanticVersion(in: String(decoding: versionOutput.stdout, as: UTF8.self))
                .map { LocalSources.version($0, isAtLeast: minimumVersion) } == true
        if let key, supported {
            versionCache.withLock { $0.markSupported(key) }
        }
        return supported
    }

    static func read(
        now: Date = .now,
        agy: URL? = Tooling.resolve("agy"),
        hasLogin: () -> Bool = AntigravityClient.hasLogin
    ) -> Result<QuotaSnapshot, ProviderError> {
        guard let agy else {
            return .failure(hasLogin()
                ? .notEntitled("Install the agy CLI, 1.1.11 or later, to see Antigravity usage.")
                : .signedOut(Provider.antigravity.signInHint))
        }
        guard isSupportedVersion(agy) else {
            return .failure(.notEntitled("Update agy to 1.1.11 or later to see Antigravity usage."))
        }
        guard let output = LocalSources.runJSONCommandWithStatus(
            agy,
            arguments: ["-p", "/usage", "--output-format", "json", "--print-timeout", "25s"],
            timeout: 30,
            maxOutput: 1 << 20
        ) else {
            return .failure(hasLogin() ? .unreachable : .signedOut(Provider.antigravity.signInHint))
        }
        if !output.succeeded {
            if let root = try? JSONFlex.object(from: output.stdout),
               root["status"] != nil || root["error"] != nil || root["message"] != nil {
                return .failure(AntigravityParser.failure(root))
            }
            return .failure(hasLogin() ? .unreachable : .signedOut(Provider.antigravity.signInHint))
        }
        do {
            return .success(try AntigravityParser.snapshot(from: output.stdout, fetchedAt: now))
        } catch let error as ProviderError {
            return .failure(error)
        } catch {
            return .failure(.parse)
        }
    }

    static func loginAttributes() -> [String: Any]? {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "gemini",
            kSecAttrAccount as String: "antigravity",
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]
        let (status, item) = KeychainGate.copyMatching(query)
        guard status == errSecSuccess else { return nil }
        return item as? [String: Any]
    }

    static func hasLogin() -> Bool {
        loginAttributes() != nil
    }

    static func sessionStamp() -> String? {
        guard let attributes = loginAttributes() else { return nil }
        let modified = (attributes[kSecAttrModificationDate as String] as? Date)?.timeIntervalSince1970 ?? 0
        return "antigravity-\(Int(modified))"
    }
}

enum AntigravityParser {
    static let known: [String: (kind: WindowKind, title: String, seconds: Double)] = [
        "gemini-weekly": (.weekly, "Gemini weekly", 7 * 86_400),
        "gemini-5h": (.session, "Gemini session", 5 * 3600),
        "3p-weekly": (.weekly, "Other models weekly", 7 * 86_400),
        "3p-5h": (.session, "Other models session", 5 * 3600),
    ]
    static let order = ["gemini-weekly", "gemini-5h", "3p-weekly", "3p-5h"]

    static func snapshot(from data: Data, fetchedAt: Date = .now) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        if let status = JSONFlex.string(root["status"]), status != "SUCCESS" {
            throw failure(root)
        }
        let body = JSONFlex.dictionary(JSONFlex.dictionary(root["command"])?["data"])
            ?? JSONFlex.dictionary(root["response"])
            ?? root
        guard let groups = JSONFlex.array(body["groups"]) else { throw ProviderError.parse }

        var byID: [String: QuotaWindow] = [:]
        var others: [QuotaWindow] = []
        for group in groups.compactMap(JSONFlex.dictionary) {
            let groupName = JSONFlex.string(group["name"]) ?? JSONFlex.string(group["displayName"])
            for bucket in (JSONFlex.array(group["buckets"]) ?? []).compactMap(JSONFlex.dictionary) {
                guard (bucket["disabled"] as? Bool) != true,
                      let fraction = remainingFraction(bucket)
                else { continue }
                let id = JSONFlex.string(bucket["id"]) ?? JSONFlex.string(bucket["bucketId"]) ?? ""
                let used = JSONFlex.clampPercent((1 - fraction) * 100)
                let reset = JSONFlex.date(bucket["reset_time"]) ?? JSONFlex.date(bucket["resetTime"])
                if let spec = known[id] {
                    byID[id] = QuotaWindow(id: id, kind: spec.kind, title: spec.title, usedPercent: used, resetsAt: reset, windowSeconds: spec.seconds)
                } else {
                    let window = JSONFlex.string(bucket["window"])
                    let kind: WindowKind = window == "5h" ? .session : window == "weekly" ? .weekly : .pool
                    let name = JSONFlex.string(bucket["name"]) ?? JSONFlex.string(bucket["displayName"]) ?? id
                    others.append(QuotaWindow(
                        id: id.isEmpty ? "bucket-\(others.count)" : id,
                        kind: kind,
                        title: [groupName, window].compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? name,
                        usedPercent: used,
                        resetsAt: reset
                    ))
                }
            }
        }
        let windows = order.compactMap { byID[$0] }.nilIfEmpty ?? others
        guard !windows.isEmpty else { throw ProviderError.parse }
        return try .headlined(by: windows, provider: .antigravity, fetchedAt: fetchedAt)
    }

    static func remainingFraction(_ bucket: [String: Any]) -> Double? {
        if let value = JSONFlex.number(bucket["remaining_fraction"]) ?? JSONFlex.number(bucket["remainingFraction"]) {
            return value
        }
        guard let nested = JSONFlex.dictionary(bucket["remaining"]) else { return nil }
        if let value = JSONFlex.number(nested["remainingFraction"]) {
            return value
        }
        return JSONFlex.string(nested["case"]) == "remainingFraction" ? JSONFlex.number(nested["value"]) : nil
    }

    static func failure(_ root: [String: Any]) -> ProviderError {
        let nestedError = JSONFlex.dictionary(root["error"])
        let code = JSONFlex.int(root["code"])
            ?? JSONFlex.int(root["status_code"])
            ?? JSONFlex.int(nestedError?["code"])
        let message = [
            root["error"],
            root["message"],
            nestedError?["message"],
            nestedError?["status"],
        ]
            .compactMap(JSONFlex.string)
            .joined(separator: " ")
            .lowercased()
        if message.contains("not logged in") || message.contains("not signed in") || message.contains("sign in") || message.contains("unauthenticated") {
            return .signedOut(Provider.antigravity.signInHint)
        }
        if code == 429 || message.contains("rate limit") || message.contains("too many requests") || message.contains("resource_exhausted") || message.contains("429") {
            return .rateLimited(until: nil)
        }
        if code == 401 || message.contains("expired") || message.contains("unauthorized") || message.contains("invalid_grant") {
            return .expired(Provider.antigravity.expiredHint)
        }
        if message.contains("not eligible") || message.contains("unsupported country") {
            return .notEntitled("Antigravity isn't available for this account.")
        }
        return .parse
    }
}

private extension Collection {
    var nilIfEmpty: Self? {
        isEmpty ? nil : self
    }
}
