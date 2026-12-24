import Foundation
import Synchronization

struct GrokClient: ProviderClient {
    var provider: Provider { .grok }
    static let defaultSecondaryBudget: TimeInterval = 4
    static let planTTL: TimeInterval = 6 * 3_600
    static let failureCooldown: TimeInterval = 15 * 60
    static let maxCacheEntries = 16
    static let settingsURL = URL(string: "https://cli-chat-proxy.grok.com/v1/settings")!

    var secondaryBudget: TimeInterval = defaultSecondaryBudget
    var now: @Sendable () -> Date = Date.init
    var loadAuth: @Sendable (_ replacing: String?) async throws -> CredentialReaders.GrokAuth = { replacing in
        if let replacing {
            return try await LoginSession.shared.grok(replacing: replacing)
        }
        return try await LoginSession.shared.grok()
    }

    private struct PlanEntry: Sendable {
        var generation: UInt64
        var label: String?
        var cachedAt: Date?
        var retryAfter: Date?
        var lastUsedSequence: UInt64
    }

    private struct PlanStore: Sendable {
        var entries: [String: PlanEntry] = [:]
        var sequence: UInt64 = 0

        mutating func reset() {
            entries.removeAll()
        }

        mutating func lookup(for accountKey: String, generation: UInt64, now: Date) -> (hit: String??, fallback: String?) {
            guard var entry = entries[accountKey] else { return (nil, nil) }
            guard entry.generation == generation else {
                entries.removeValue(forKey: accountKey)
                return (nil, nil)
            }
            if let cachedAt = entry.cachedAt {
                let age = now.timeIntervalSince(cachedAt)
                if age >= 0, age < GrokClient.planTTL {
                    sequence &+= 1
                    entry.lastUsedSequence = sequence
                    entries[accountKey] = entry
                    return (.some(entry.label), entry.label)
                }
            }
            if let retryAfter = entry.retryAfter {
                let remaining = retryAfter.timeIntervalSince(now)
                if remaining > 0, remaining <= ProviderStatus.longestRetry {
                    sequence &+= 1
                    entry.lastUsedSequence = sequence
                    entries[accountKey] = entry
                    return (.some(entry.label), entry.label)
                }
            }
            return (nil, entry.label)
        }

        mutating func storeSuccess(_ label: String?, for accountKey: String, generation: UInt64, now: Date) {
            sequence &+= 1
            entries[accountKey] = PlanEntry(
                generation: generation,
                label: label,
                cachedAt: now,
                retryAfter: nil,
                lastUsedSequence: sequence
            )
            trimIfNeeded()
        }

        mutating func storeCooldown(until retryAfter: Date, for accountKey: String, generation: UInt64) {
            sequence &+= 1
            var entry = entries[accountKey].flatMap { $0.generation == generation ? $0 : nil }
                ?? PlanEntry(generation: generation, label: nil, cachedAt: nil, retryAfter: nil, lastUsedSequence: 0)
            entry.retryAfter = retryAfter
            entry.lastUsedSequence = sequence
            entries[accountKey] = entry
            trimIfNeeded()
        }

        private mutating func trimIfNeeded() {
            if entries.count > GrokClient.maxCacheEntries,
               let oldest = entries.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                entries.removeValue(forKey: oldest)
            }
        }
    }

    private enum FetchOutcome: Sendable {
        case success(String?)
        case rateLimited(Date?)
        case failed
    }

    private static let planCache = Mutex(PlanStore())

    static func resetPlanCache() {
        planCache.withLock { $0.reset() }
    }

    func credentialsChanged() {
        Self.resetPlanCache()
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        do {
            let auth = try await loadAuth(nil)
            let snapshot = try await billing(auth)
            return .success(snapshot)
        } catch let error as ProviderError {
            return .failure(error)
        } catch {
            return .failure(.unreachable)
        }
    }

    private func billing(_ auth: CredentialReaders.GrokAuth) async throws -> QuotaSnapshot {
        let url = PhoneSignIn.Grok.usageURL
        do {
            return try await billing(auth, url: url)
        } catch ProviderError.expired {
            let fresh = try await loadAuth(auth.accessToken)
            guard fresh.accessToken != auth.accessToken else {
                throw ProviderError.expired(Provider.grok.expiredHint)
            }
            return try await billing(fresh, url: url)
        }
    }

    private func billing(_ auth: CredentialReaders.GrokAuth, url: URL) async throws -> QuotaSnapshot {
        var headers: [String: String] = [:]
        if let userID = auth.userID {
            headers["x-userid"] = userID
        }
        let data = try await TokenroomHTTP.get(url, token: auth.accessToken, headers: headers, provider: .grok)
        let timestamp = now()
        var snapshot = try GrokParser.snapshot(from: data, fetchedAt: timestamp)
        let scope = auth.userID.flatMap { $0.isEmpty ? nil : $0 } ?? PhoneSignIn.grokUser(auth.accessToken) ?? auth.accessToken
        let accountKey = TokenroomHTTP.sha256Hex(scope)
        snapshot.planLabel = await planLabel(accountKey: accountKey, token: auth.accessToken, headers: headers, now: timestamp)
        return snapshot
    }

    private func planLabel(accountKey: String, token: String, headers: [String: String], now: Date) async -> String? {
        let generation = TokenroomHTTP.sessionGeneration
        let state = Self.planCache.withLock { $0.lookup(for: accountKey, generation: generation, now: now) }
        if let hit = state.hit {
            return hit
        }
        let request = TokenroomHTTP.request(Self.settingsURL, token: token, headers: headers)
        let outcome = await TimeLimit.run(secondaryBudget, otherwise: FetchOutcome.failed) {
            do {
                let (data, response) = try await TokenroomHTTP.data(for: request)
                if response.statusCode == 429 {
                    let retry = TokenroomHTTP.retryDate(response.value(forHTTPHeaderField: "Retry-After"), now: now)
                    return .rateLimited(retry)
                }
                guard (200..<300).contains(response.statusCode) else { return .failed }
                return .success(GrokParser.planLabel(fromSettings: data))
            } catch {
                return .failed
            }
        }
        switch outcome {
        case .success(let label):
            if TokenroomHTTP.sessionGeneration == generation {
                Self.planCache.withLock { $0.storeSuccess(label, for: accountKey, generation: generation, now: now) }
            }
            return label
        case .rateLimited(let until):
            if TokenroomHTTP.sessionGeneration == generation {
                let retryAt = ProviderStatus.clampedRetry(until, now: now)
                Self.planCache.withLock { $0.storeCooldown(until: retryAt, for: accountKey, generation: generation) }
            }
            return state.fallback
        case .failed:
            if TokenroomHTTP.sessionGeneration == generation {
                Self.planCache.withLock { $0.storeCooldown(until: now.addingTimeInterval(Self.failureCooldown), for: accountKey, generation: generation) }
            }
            return state.fallback
        }
    }
}
