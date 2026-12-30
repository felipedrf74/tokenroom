import Foundation
import Synchronization

struct CopilotClient: ProviderClient {
    let provider = Provider.copilot
    static let userURL = URL(string: "https://api.github.com/copilot_internal/user")!
    static let fallbackCacheTTL: TimeInterval = 3600
    static let maxFallbackEntries = 16
    var keys = CredentialReaders.apiKeys

    private static let fallbackCache = GenerationCache<String, Bool>(
        limit: maxFallbackEntries,
        ttl: fallbackCacheTTL
    )

    static func resetFallbackCache() {
        fallbackCache.removeAll()
    }

    func credentialsChanged() {
        Self.resetFallbackCache()
        APIKeyClient.resetCopilotLoginCache()
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let login = await BlockingIO.run({ CopilotCredentials.token() })
        let keys = self.keys
        let generation = TokenroomHTTP.sessionGeneration
        let now = Date()
        var cachedPasted: (String, String?)?
        var readPasted = false
        func loadPasted() async -> (String, String?)? {
            if !readPasted {
                readPasted = true
                cachedPasted = await BlockingIO.run({ keys.key(for: .copilot).map { ($0, keys.metadata(for: .copilot)?.region) } })
            }
            return cachedPasted
        }

        var failure = ProviderError.signedOut(provider.signInHint)
        var pendingFallbackHash: String?
        var skippedInternalHash: String?
        if let token = login {
            let tokenHash = TokenroomHTTP.sha256Hex(token)
            let skipInternal: Bool
            if Self.fallbackCache.value(for: tokenHash, generation: generation, now: now) == true,
               await loadPasted() != nil {
                skipInternal = true
                skippedInternalHash = tokenHash
            } else {
                skipInternal = false
            }

            if !skipInternal {
                var status: Int?
                do {
                    let request = TokenroomHTTP.request(Self.userURL, token: nil, headers: ["Authorization": "token \(token)"])
                    let (data, response) = try await TokenroomHTTP.data(for: request)
                    status = response.statusCode
                    if [403, 429].contains(response.statusCode),
                       let limited = APIKeyClient.githubRateLimit(response, body: data) {
                        throw limited
                    }
                    try TokenroomHTTP.check(response, provider: provider)
                    return .success(try CopilotParser.snapshot(from: data))
                } catch let error as ProviderError {
                    if case .expired = error {
                        CopilotCredentials.invalidate()
                    }
                    failure = error
                } catch {
                    failure = .unreachable
                }
                guard Self.fallsBack(after: failure, status: status) else { return .failure(failure) }
                if Self.isPermanentFallback(failure: failure, status: status) {
                    pendingFallbackHash = tokenHash
                }
            }
        }
        guard let pasted = await loadPasted() else {
            return .failure(failure)
        }
        do {
            var snapshot = try await APIKeyClient.copilotSnapshot(key: pasted.0, planName: pasted.1)
            snapshot.source = "copilot-token"
            if let tokenHash = pendingFallbackHash, TokenroomHTTP.sessionGeneration == generation {
                Self.fallbackCache.store(true, for: tokenHash, generation: generation, at: now)
            }
            return .success(snapshot)
        } catch let error as ProviderError {
            if let tokenHash = skippedInternalHash, Self.clearsFallbackCache(after: error) {
                Self.fallbackCache.remove(for: tokenHash)
            }
            return .failure(error)
        } catch {
            return .failure(.unreachable)
        }
    }

    private static func clearsFallbackCache(after error: ProviderError) -> Bool {
        switch error {
        case .expired, .notEntitled, .signedOut:
            true
        case .rateLimited, .unreachable, .parse, .noActiveLimit:
            false
        }
    }

    static func isPermanentFallback(failure: ProviderError, status: Int?) -> Bool {
        if case .notEntitled = failure { return true }
        return status.map { [400, 404, 422].contains($0) } ?? false
    }

    static func fallsBack(after failure: ProviderError, status: Int?) -> Bool {
        switch failure {
        case .expired, .signedOut, .notEntitled, .parse, .noActiveLimit:
            true
        default:
            status.map { [400, 404, 422].contains($0) } ?? false
        }
    }
}

enum CopilotParser {
    static func snapshot(from data: Data, fetchedAt: Date = .now, calendar: Calendar = .gregorianUTC) throws -> QuotaSnapshot {
        let root = try JSONFlex.object(from: data)
        let resetsAt = JSONFlex.date(root["quota_reset_date_utc"])
            ?? JSONFlex.date(root["quota_reset_date"])
            ?? JSONFlex.date(root["limited_user_reset_date"])
        let startsAt = resetsAt.flatMap { calendar.date(byAdding: .month, value: -1, to: $0) }

        var windows: [QuotaWindow] = []
        var sawKnownQuotaSection = false
        var sawUnreadable = false
        let knownIDs = Set(buckets.map(\.id))
        for section in ["quota_snapshots", "limited_user_quotas", "monthly_quotas"] {
            if let raw = root[section], !(raw is NSNull), JSONFlex.dictionary(raw) == nil {
                sawUnreadable = true
            }
        }
        if let snapshots = JSONFlex.dictionary(root["quota_snapshots"]) {
            sawKnownQuotaSection = true
            let credits = (root["token_based_billing"] as? Bool) == true
            for (id, title, unit) in buckets {
                let named = id == "premium_interactions" && credits ? (title: "AI credits", unit: "credits") : (title: title, unit: unit)
                guard let rawBucket = snapshots[id], !(rawBucket is NSNull) else { continue }
                guard let bucket = JSONFlex.dictionary(rawBucket) else {
                    sawUnreadable = true
                    continue
                }
                switch parseBucket(bucket, id: id, title: named.title, unit: named.unit, resetsAt: resetsAt, startsAt: startsAt) {
                case .window(let window):
                    windows.append(window)
                case .hidden:
                    break
                case .unreadable:
                    sawUnreadable = true
                }
            }
            if snapshots.contains(where: { !knownIDs.contains($0.key) && JSONFlex.number($0.value) == nil && showsQuota($0.key, $0.value) }) {
                sawUnreadable = true
            }
        } else if let left = JSONFlex.dictionary(root["limited_user_quotas"]),
                  let limits = JSONFlex.dictionary(root["monthly_quotas"]) {
            sawKnownQuotaSection = true
            for (id, title, unit) in buckets {
                let rawLimit = limits[id]
                let rawLeft = left[id]
                let hasLimit = rawLimit.map { !($0 is NSNull) } ?? false
                let hasLeft = rawLeft.map { !($0 is NSNull) } ?? false
                guard hasLimit || hasLeft else { continue }
                if !hasLimit, let remaining = JSONFlex.number(rawLeft), remaining <= 0 { continue }
                guard let limit = JSONFlex.number(rawLimit) else {
                    sawUnreadable = true
                    continue
                }
                if limit <= 0 { continue }
                guard let remaining = JSONFlex.number(rawLeft) else {
                    sawUnreadable = true
                    continue
                }
                windows.append(QuotaWindow(
                    id: id, kind: .monthly, title: title,
                    usedPercent: JSONFlex.clampPercent((limit - remaining) / limit * 100),
                    resetsAt: resetsAt, startsAt: startsAt,
                    amount: QuotaAmount(used: limit - remaining, limit: limit, remaining: remaining, unit: unit)
                ))
            }
            if limits.contains(where: { !knownIDs.contains($0.key) && showsQuota($0.key, $0.value) })
                || left.contains(where: { !knownIDs.contains($0.key) && showsQuota($0.key, $0.value) }) {
                sawUnreadable = true
            }
        }
        guard !windows.isEmpty else {
            let indicatesNoPlan = (root["chat_enabled"] as? Bool) == false
                || (root["can_signup_for_limited"] as? Bool) == true
            if sawUnreadable || (!sawKnownQuotaSection && !indicatesNoPlan) {
                throw ProviderError.parse
            }
            throw ProviderError.notEntitled("Copilot didn't report a monthly quota for this account.")
        }
        return try .headlined(by: windows, provider: .copilot, fetchedAt: fetchedAt, planLabel: planLabel(root))
    }

    static let buckets: [(id: String, title: String, unit: String)] = [
        ("premium_interactions", "Premium requests", "requests"),
        ("chat", "Chat", "messages"),
        ("completions", "Completions", "completions"),
    ]

    private enum BucketOutcome {
        case window(QuotaWindow)
        case hidden
        case unreadable
    }

    private static func showsQuota(_ key: String, _ value: Any) -> Bool {
        guard !JSONFlex.isBoundary(key) else { return false }
        if let number = JSONFlex.number(value) { return number > 0 }
        if let entries = JSONFlex.array(value) { return entries.contains { showsQuota(key, $0) } }
        guard let bucket = JSONFlex.dictionary(value) else { return false }
        if case .hidden = parseBucket(bucket, id: key, title: key, unit: "", resetsAt: nil, startsAt: nil) { return false }
        return bucket.contains { showsQuota($0.key, $0.value) }
    }

    private static func parseBucket(_ bucket: [String: Any], id: String, title: String, unit: String, resetsAt: Date?, startsAt: Date?) -> BucketOutcome {
        let entitlement = JSONFlex.number(bucket["entitlement"])
        let remaining = JSONFlex.number(bucket["remaining"]) ?? JSONFlex.number(bucket["quota_remaining"])
        if (bucket["unlimited"] as? Bool) == true || entitlement == -1 {
            return .hidden
        }
        if (bucket["has_quota"] as? Bool) == false, entitlement == nil || entitlement == 0 {
            return .hidden
        }
        guard let entitlement else { return .unreadable }
        if entitlement == 0 { return .hidden }
        guard entitlement > 0 else { return .unreadable }
        let percentLeft = JSONFlex.number(bucket["percent_remaining"]) ?? remaining.map { $0 / entitlement * 100 }
        guard let percentLeft else { return .unreadable }
        return .window(QuotaWindow(
            id: id, kind: .monthly, title: title,
            usedPercent: JSONFlex.clampPercent(100 - percentLeft),
            resetsAt: resetsAt, startsAt: startsAt,
            amount: remaining.map { QuotaAmount(used: entitlement - $0, limit: entitlement, remaining: max($0, 0), unit: unit) }
        ))
    }

    static func planLabel(_ root: [String: Any]) -> String? {
        let sku = JSONFlex.string(root["access_type_sku"])?.lowercased() ?? ""
        let plan = JSONFlex.string(root["copilot_plan"])?.lowercased() ?? ""
        let name: String? = if sku.contains("free") {
            "Free"
        } else if sku.contains("educat") {
            "Pro (Education)"
        } else if sku.contains("plus") || plan.contains("pro_plus") {
            "Pro+"
        } else if sku.contains("enterprise") || plan == "enterprise" {
            "Enterprise"
        } else if sku.contains("business") || plan == "business" {
            "Business"
        } else if sku.contains("subscriber") {
            "Pro"
        } else if !plan.isEmpty {
            plan.replacingOccurrences(of: "_", with: " ").capitalized
        } else {
            nil
        }
        return name.map { "Copilot \($0)" }
    }
}

enum CopilotCredentials {
    private static let cache = Mutex<(token: String, readAt: Date)?>(nil)
    static let cacheTTL: TimeInterval = 5 * 60

    static var configDirectory: URL {
        if let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !config.isEmpty {
            return URL(fileURLWithPath: config, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
    }

    static func token(configDirectory: URL = CopilotCredentials.configDirectory) -> String? {
        if let cached = cache.withLock({ $0 }), Date().timeIntervalSince(cached.readAt) < cacheTTL {
            return cached.token
        }
        let token = copilotToken(configDirectory: configDirectory) ?? ghToken(configDirectory: configDirectory)
        if let token {
            cache.withLock { $0 = (token, Date()) }
        }
        return token
    }

    static func invalidate() {
        cache.withLock { $0 = nil }
        CopilotClient.resetFallbackCache()
    }

    private static let editorStampPrefix = "editor:"

    static func isEditorStamp(_ stamp: String) -> Bool {
        stamp.hasPrefix(editorStampPrefix)
    }

    static func sessionStamp(configDirectory: URL = CopilotCredentials.configDirectory) -> String? {
        for file in ["github-copilot/apps.json", "github-copilot/hosts.json"] {
            let url = configDirectory.appendingPathComponent(file)
            if copilotToken(in: url) != nil, let stamp = LocalSources.fileStamp(url) {
                return editorStampPrefix + stamp
            }
        }
        let hosts = configDirectory.appendingPathComponent("gh/hosts.yml")
        guard let text = try? String(contentsOf: hosts, encoding: .utf8), ghHost(text) != nil else { return nil }
        return LocalSources.fileStamp(hosts)
    }

    static func copilotToken(configDirectory: URL) -> String? {
        ["github-copilot/apps.json", "github-copilot/hosts.json"].lazy
            .compactMap { copilotToken(in: configDirectory.appendingPathComponent($0)) }
            .first
    }

    static func copilotToken(in file: URL) -> String? {
        guard let data = try? Data(contentsOf: file), let root = try? JSONFlex.object(from: data) else { return nil }
        for key in root.keys.sorted() where key == "github.com" || key.hasPrefix("github.com:") {
            if let token = JSONFlex.string(JSONFlex.dictionary(root[key])?["oauth_token"]), !token.isEmpty {
                return token
            }
        }
        return nil
    }

    static func ghToken(configDirectory: URL) -> String? {
        let hosts = configDirectory.appendingPathComponent("gh/hosts.yml")
        guard let text = try? String(contentsOf: hosts, encoding: .utf8), let host = ghHost(text) else { return nil }
        if let token = host.token {
            return token
        }
        guard let stored = CredentialReaders.securityGenericPassword(service: "gh:github.com", account: host.user) else { return nil }
        return decodeKeyring(stored)
    }

    static func ghHost(_ yaml: String) -> (user: String?, token: String?)? {
        var inHost = false
        var childIndent: Int?
        var user: String?
        var token: String?
        for line in yaml.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let indent = line.prefix { $0 == " " }.count
            if indent == 0 {
                inHost = trimmed == "github.com:"
                childIndent = nil
                continue
            }
            guard inHost, let colon = trimmed.firstIndex(of: ":") else { continue }
            if childIndent == nil {
                childIndent = indent
            }
            guard indent == childIndent else { continue }
            let key = trimmed[..<colon]
            let value = unquote(trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            if key == "user", !value.isEmpty {
                user = value
            } else if key == "oauth_token", !value.isEmpty {
                token = value
            }
        }
        guard user != nil || token != nil else { return nil }
        return (user, token)
    }

    static func decodeKeyring(_ value: String) -> String? {
        if value.hasPrefix("go-keyring-base64:") {
            return Data(base64Encoded: String(value.dropFirst("go-keyring-base64:".count))).flatMap { String(data: $0, encoding: .utf8) }
        }
        if value.hasPrefix("go-keyring-encoded:") {
            let hex = Array(value.dropFirst("go-keyring-encoded:".count).utf8)
            guard hex.count.isMultiple(of: 2) else { return nil }
            var bytes: [UInt8] = []
            for index in stride(from: 0, to: hex.count, by: 2) {
                guard let byte = UInt8(String(decoding: hex[index..<index + 2], as: UTF8.self), radix: 16) else { return nil }
                bytes.append(byte)
            }
            return String(bytes: bytes, encoding: .utf8)
        }
        return value.isEmpty ? nil : value
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast())
    }
}
