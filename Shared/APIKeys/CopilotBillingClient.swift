import Foundation
import Synchronization

private enum CopilotLoginCache {
    static let ttl: TimeInterval = 24 * 3600
    static let maxEntries = 16

    struct Entry: Sendable {
        var generation: UInt64
        var login: String
        var cachedAt: Date
        var lastUsedSequence: UInt64
    }

    private struct Store: Sendable {
        var entries: [String: Entry] = [:]
        var sequence: UInt64 = 0

        mutating func reset() {
            entries.removeAll()
        }

        mutating func login(for keyHash: String, generation: UInt64, now: Date) -> String? {
            guard var entry = entries[keyHash] else { return nil }
            let age = now.timeIntervalSince(entry.cachedAt)
            guard entry.generation == generation, age >= 0, age < CopilotLoginCache.ttl else {
                entries.removeValue(forKey: keyHash)
                return nil
            }
            sequence &+= 1
            entry.lastUsedSequence = sequence
            entries[keyHash] = entry
            return entry.login
        }

        mutating func store(_ login: String, for keyHash: String, generation: UInt64, now: Date) {
            sequence &+= 1
            entries[keyHash] = Entry(generation: generation, login: login, cachedAt: now, lastUsedSequence: sequence)
            if entries.count > CopilotLoginCache.maxEntries,
               let oldest = entries.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                entries.removeValue(forKey: oldest)
            }
        }

        mutating func remove(for keyHash: String) {
            entries.removeValue(forKey: keyHash)
        }
    }

    private static let store = Mutex(Store())

    static func reset() {
        store.withLock { $0.reset() }
    }

    static func login(for keyHash: String, generation: UInt64, now: Date) -> String? {
        store.withLock { $0.login(for: keyHash, generation: generation, now: now) }
    }

    static func store(_ login: String, for keyHash: String, generation: UInt64, now: Date) {
        store.withLock { $0.store(login, for: keyHash, generation: generation, now: now) }
    }

    static func remove(for keyHash: String) {
        store.withLock { $0.remove(for: keyHash) }
    }
}

extension APIKeyClient {
    static func resetCopilotLoginCache() {
        CopilotLoginCache.reset()
    }

    static func copilotSnapshot(key: String, planName: String?, now: Date = .now) async throws -> QuotaSnapshot {
        let plan = CopilotBilling.plan(named: planName)
        let keyHash = TokenroomHTTP.sha256Hex(key)
        let generation = TokenroomHTTP.sessionGeneration

        let login: String
        let loginFromCache: Bool
        if let cached = CopilotLoginCache.login(for: keyHash, generation: generation, now: now) {
            login = cached
            loginFromCache = true
        } else {
            let user = try await copilotGet(URL(string: "https://api.github.com/user")!, key: key, keyHash: keyHash)
            let fetched = try CopilotBilling.login(from: user)
            if TokenroomHTTP.sessionGeneration == generation {
                CopilotLoginCache.store(fetched, for: keyHash, generation: generation, now: now)
            }
            login = fetched
            loginFromCache = false
        }

        let month = CopilotBilling.month(containing: now)
        func usageURL(for login: String) -> URL {
            let path = login.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? login
            var components = URLComponents(string: "https://api.github.com/users/\(path)/settings/billing/\(plan.isLegacy ? "premium_request" : "ai_credit")/usage")!
            components.queryItems = [
                URLQueryItem(name: "year", value: String(month.year)),
                URLQueryItem(name: "month", value: String(month.month)),
            ]
            return components.url!
        }

        let usage: Data
        do {
            usage = try await copilotGet(usageURL(for: login), key: key, keyHash: keyHash)
        } catch let error as ProviderError {
            if loginFromCache, case .notEntitled = error {
                let user = try await copilotGet(URL(string: "https://api.github.com/user")!, key: key, keyHash: keyHash)
                let refreshed = try CopilotBilling.login(from: user)
                if TokenroomHTTP.sessionGeneration == generation {
                    CopilotLoginCache.store(refreshed, for: keyHash, generation: generation, now: now)
                }
                guard refreshed != login else { throw error }
                usage = try await copilotGet(usageURL(for: refreshed), key: key, keyHash: keyHash)
            } else {
                throw error
            }
        }
        return try CopilotBilling.snapshot(used: try CopilotBilling.used(from: usage), plan: plan, now: now)
    }

    private static func copilotGet(_ url: URL, key: String, keyHash: String) async throws -> Data {
        let (data, response) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: key, headers: CopilotBilling.headers))
        switch response.statusCode {
        case 401:
            CopilotLoginCache.remove(for: keyHash)
            throw ProviderError.expired(CopilotBilling.tokenExpiredHint)
        case 403, 429:
            if let limited = githubRateLimit(response, body: data) { throw limited }
            if response.statusCode == 429 { throw ProviderError.rateLimited(until: nil) }
            CopilotLoginCache.remove(for: keyHash)
            throw ProviderError.notEntitled("This token can't read Copilot usage. Create a fine-grained token with the Plan (read) account permission.")
        case 404:
            CopilotLoginCache.remove(for: keyHash)
            throw ProviderError.notEntitled("GitHub has no Copilot usage for this account. Copilot through an organization isn't included.")
        default:
            try TokenroomHTTP.check(response, provider: .copilot)
            return data
        }
    }

    static func githubRateLimit(_ response: HTTPURLResponse, body: Data = Data(), now: Date = .now) -> ProviderError? {
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
        let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")?.trimmingCharacters(in: .whitespaces)
        guard retryAfter != nil || remaining == "0" else {
            let message = ((try? JSONFlex.object(from: body)).flatMap { JSONFlex.string($0["message"]) } ?? "").lowercased()
            return message.contains("secondary rate limit") || message.contains("rate limit exceeded") ? .rateLimited(until: nil) : nil
        }
        if let until = TokenroomHTTP.retryDate(retryAfter, now: now) {
            return .rateLimited(until: until)
        }
        let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset")
            .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
            .map(Date.init(timeIntervalSince1970:))
        return .rateLimited(until: reset)
    }
}
