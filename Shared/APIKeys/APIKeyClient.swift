import Foundation
import Synchronization

struct APIKeyCredential: Sendable, Equatable {
    var key: String
    var region: String?
    var source: String?
}

struct APIKeyClient: ProviderClient {
    let provider: Provider
    var keys = APIKeyStore()
    var localCredential: (@Sendable (Provider) throws -> APIKeyCredential?)? = nil

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let keys = self.keys
        let provider = self.provider
        let local = localCredential
        do {
            let credential = try await BlockingIO.run { () throws -> APIKeyCredential? in
                if let key = keys.key(for: provider) {
                    return APIKeyCredential(key: key, region: keys.metadata(for: provider)?.region)
                }
                return try local?(provider)
            }
            guard let credential else {
                return .failure(.signedOut(provider.signInHint))
            }
            var snapshot = try await Self.snapshot(for: provider, key: credential.key, region: credential.region)
            snapshot.source = credential.source
            return .success(snapshot)
        } catch let error as ProviderError {
            return .failure(error)
        } catch {
            return .failure(.unreachable)
        }
    }

    static func snapshot(for provider: Provider, key: String, region: String?) async throws -> QuotaSnapshot {
        switch provider {
        case .openrouter:
            let data = try await TokenroomHTTP.get(URL(string: "https://openrouter.ai/api/v1/key")!, token: key, provider: provider)
            return try OpenRouterParser.snapshot(from: data)
        case .deepseek:
            let data = try await TokenroomHTTP.get(URL(string: "https://api.deepseek.com/user/balance")!, token: key, provider: provider)
            return try DeepSeekParser.snapshot(from: data)
        case .moonshot:
            let data = try await TokenroomHTTP.get(MoonshotEndpoint.balanceURL(region: region), token: key, provider: provider)
            return try MoonshotParser.snapshot(from: data, region: region)
        case .vercelGateway:
            let data = try await TokenroomHTTP.get(URL(string: "https://ai-gateway.vercel.sh/v1/credits")!, token: key, provider: provider)
            return try VercelGatewayParser.snapshot(from: data)
        case .openaiOrg, .anthropicOrg, .xaiOrg:
            return try await orgSnapshot(for: provider, key: key)
        case .zai:
            let data = try await TokenroomHTTP.get(CodingPlanEndpoint.zaiQuota(region: region), token: key, provider: provider)
            return try ZaiParser.snapshot(from: data)
        case .kimiCode:
            let data = try await TokenroomHTTP.get(CodingPlanEndpoint.kimiUsages(region: region), token: key, provider: provider)
            return try KimiCodeParser.snapshot(from: data)
        case .minimax:
            return try await minimaxSnapshot(key: key, region: region)
        case .copilot:
            return try await copilotSnapshot(key: key, planName: region)
        case .opencodeGo:
            let (data, response) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(CodingPlanEndpoint.opencodeGoUsage, token: key))
            if let error = OpenCodeGoParser.error(status: response.statusCode, body: data) {
                throw error
            }
            try TokenroomHTTP.check(response, provider: provider)
            return try OpenCodeGoParser.snapshot(from: data)
        default:
            throw ProviderError.parse
        }
    }

    struct KeyCheck: Sendable {
        var snapshot: QuotaSnapshot
        var warning: String?
    }

    static func check(for provider: Provider, key: String, region: String?) async throws -> KeyCheck {
        if provider == .xaiOrg {
            let result = try await xaiOrgResult(key: key, forceFreshValidation: true)
            let warning = result.canWrite
                ? "This key can also change your team's keys or billing. Tokenroom only reads with it, but a key limited to reading billing is safer."
                : nil
            return KeyCheck(snapshot: result.snapshot, warning: warning)
        }
        let snapshot = try await snapshot(for: provider, key: key, region: region)
        return KeyCheck(snapshot: snapshot, warning: nil)
    }

    static let miniMaxEndpointTTL: TimeInterval = 3600
    static let maxMiniMaxEndpointEntries = 16

    private struct MiniMaxEndpointKey: Hashable, Sendable {
        var keyHash: String
        var isChina: Bool
    }

    private struct MiniMaxEndpointEntry: Sendable {
        var generation: UInt64
        var cachedAt: Date
        var lastUsedSequence: UInt64
    }

    private struct MiniMaxEndpointStore: Sendable {
        var entries: [MiniMaxEndpointKey: MiniMaxEndpointEntry] = [:]
        var sequence: UInt64 = 0

        mutating func reset() {
            entries.removeAll()
        }

        mutating func prefersLegacy(for key: MiniMaxEndpointKey, generation: UInt64, now: Date) -> Bool {
            guard var entry = entries[key] else { return false }
            let age = now.timeIntervalSince(entry.cachedAt)
            guard entry.generation == generation, age >= 0, age < APIKeyClient.miniMaxEndpointTTL else {
                entries.removeValue(forKey: key)
                return false
            }
            sequence &+= 1
            entry.lastUsedSequence = sequence
            entries[key] = entry
            return true
        }

        mutating func recordLegacy(for key: MiniMaxEndpointKey, generation: UInt64, now: Date) {
            sequence &+= 1
            entries[key] = MiniMaxEndpointEntry(generation: generation, cachedAt: now, lastUsedSequence: sequence)
            if entries.count > APIKeyClient.maxMiniMaxEndpointEntries,
               let oldest = entries.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                entries.removeValue(forKey: oldest)
            }
        }

        mutating func remove(for key: MiniMaxEndpointKey) {
            entries.removeValue(forKey: key)
        }
    }

    private static let miniMaxEndpointCache = Mutex(MiniMaxEndpointStore())

    static func resetMiniMaxEndpointCache() {
        miniMaxEndpointCache.withLock { $0.reset() }
    }

    static func minimaxSnapshot(key: String, region: String?, now: Date = .now) async throws -> QuotaSnapshot {
        let cacheKey = MiniMaxEndpointKey(keyHash: TokenroomHTTP.sha256Hex(key), isChina: CodingPlanEndpoint.isChina(region))
        let generation = TokenroomHTTP.sessionGeneration

        if miniMaxEndpointCache.withLock({ $0.prefersLegacy(for: cacheKey, generation: generation, now: now) }) {
            do {
                return try await minimaxCodingPlan(key: key, region: region)
            } catch let error as ProviderError {
                miniMaxEndpointCache.withLock { $0.remove(for: cacheKey) }
                switch error {
                case .rateLimited, .expired:
                    throw error
                case .notEntitled, .parse, .noActiveLimit, .unreachable, .signedOut:
                    return try await probeMiniMaxTokenPlanFirst(key: key, region: region, cacheKey: cacheKey, generation: generation, now: now)
                }
            } catch {
                miniMaxEndpointCache.withLock { $0.remove(for: cacheKey) }
                throw error
            }
        }

        return try await probeMiniMaxTokenPlanFirst(key: key, region: region, cacheKey: cacheKey, generation: generation, now: now)
    }

    private static func probeMiniMaxTokenPlanFirst(
        key: String,
        region: String?,
        cacheKey: MiniMaxEndpointKey,
        generation: UInt64,
        now: Date
    ) async throws -> QuotaSnapshot {
        let request = TokenroomHTTP.request(CodingPlanEndpoint.minimaxRemains(region: region, legacy: false), token: key)
        let (data, response) = try await TokenroomHTTP.data(for: request)
        if ![404, 405].contains(response.statusCode) {
            try TokenroomHTTP.check(response, provider: .minimax)
            do {
                let snapshot = try MiniMaxParser.snapshot(from: data)
                miniMaxEndpointCache.withLock { $0.remove(for: cacheKey) }
                return snapshot
            } catch ProviderError.parse {
            } catch let notIncluded as ProviderError {
                guard case .notEntitled = notIncluded else { throw notIncluded }
                let snapshot = try await minimaxCodingPlan(key: key, region: region, otherwise: notIncluded)
                if TokenroomHTTP.sessionGeneration == generation {
                    miniMaxEndpointCache.withLock { $0.recordLegacy(for: cacheKey, generation: generation, now: now) }
                }
                return snapshot
            }
        }
        let snapshot = try await minimaxCodingPlan(key: key, region: region)
        if TokenroomHTTP.sessionGeneration == generation {
            miniMaxEndpointCache.withLock { $0.recordLegacy(for: cacheKey, generation: generation, now: now) }
        }
        return snapshot
    }

    private static func minimaxCodingPlan(key: String, region: String?, otherwise: ProviderError? = nil) async throws -> QuotaSnapshot {
        let request = TokenroomHTTP.request(CodingPlanEndpoint.minimaxRemains(region: region, legacy: true), token: key)
        let (data, response) = try await TokenroomHTTP.data(for: request)
        if let otherwise, [404, 405].contains(response.statusCode) { throw otherwise }
        try TokenroomHTTP.check(response, provider: .minimax)
        do {
            return try MiniMaxParser.snapshot(from: data, legacy: true)
        } catch let error as ProviderError {
            guard let otherwise else { throw error }
            switch error {
            case .notEntitled, .parse: throw otherwise
            default: throw error
            }
        }
    }
}
