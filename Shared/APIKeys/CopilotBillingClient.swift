import Foundation

extension APIKeyClient {
    private static let copilotLoginCache = GenerationCache<String, String>(limit: 16, ttl: 24 * 3600)

    static func resetCopilotLoginCache() {
        copilotLoginCache.removeAll()
    }

    static func copilotSnapshot(key: String, planName: String?, now: Date = .now) async throws -> QuotaSnapshot {
        let plan = CopilotBilling.plan(named: planName)
        let keyHash = TokenroomHTTP.sha256Hex(key)
        let generation = TokenroomHTTP.sessionGeneration

        let login: String
        let loginFromCache: Bool
        if let cached = copilotLoginCache.value(for: keyHash, generation: generation, now: now) {
            login = cached
            loginFromCache = true
        } else {
            let user = try await copilotGet(URL(string: "https://api.github.com/user")!, key: key, keyHash: keyHash)
            let fetched = try CopilotBilling.login(from: user)
            if TokenroomHTTP.sessionGeneration == generation {
                copilotLoginCache.store(fetched, for: keyHash, generation: generation, at: now)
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
                    copilotLoginCache.store(refreshed, for: keyHash, generation: generation, at: now)
                }
                guard refreshed != login else { throw error }
                usage = try await copilotGet(usageURL(for: refreshed), key: key, keyHash: keyHash)
            } else {
                throw error
            }
        }
        let reading = try CopilotBilling.usage(from: usage)
        return try CopilotBilling.snapshot(used: reading.used, plan: plan, parts: reading.parts, now: now)
    }

    private static func copilotGet(_ url: URL, key: String, keyHash: String) async throws -> Data {
        let (data, response) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: key, headers: CopilotBilling.headers))
        switch response.statusCode {
        case 401:
            copilotLoginCache.remove(for: keyHash)
            throw ProviderError.expired(CopilotBilling.tokenExpiredHint)
        case 403, 429:
            if let limited = githubRateLimit(response, body: data) { throw limited }
            if response.statusCode == 429 { throw ProviderError.rateLimited(until: nil) }
            copilotLoginCache.remove(for: keyHash)
            throw ProviderError.notEntitled("This token can't read Copilot usage. Create a fine-grained token with the Plan (read) account permission.")
        case 404:
            copilotLoginCache.remove(for: keyHash)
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
