import Foundation

struct APIKeyCredential: Sendable, Equatable {
    var key: String
    var region: String?
    var source: String?
}

struct APIKeyClient: ProviderClient {
    let provider: Provider
    var keys = APIKeyStore()
    var localCredential: (@Sendable (Provider) throws -> APIKeyCredential?)? = nil

    struct Revision: Equatable, Sendable {
        let addedAt: Date
        let keyHash: String
        let region: String?

        init(addedAt: Date, key: String, region: String?) {
            self.addedAt = addedAt
            self.keyHash = TokenroomHTTP.sha256Hex(key)
            self.region = region
        }
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        await fetch(includingRevision: false).result
    }

    func fetch(includingRevision: Bool) async -> (result: Result<QuotaSnapshot, ProviderError>, revision: Revision?) {
        let keys = self.keys
        let provider = self.provider
        let local = localCredential
        do {
            let (credential, addedAt) = try await BlockingIO.run { () throws -> (APIKeyCredential?, Date?) in
                func stored() -> (APIKeyCredential, Date?)? {
                    guard let key = keys.key(for: provider) else { return nil }
                    let metadata = keys.metadata(for: provider)
                    return (APIKeyCredential(key: key, region: metadata?.region), metadata?.addedAt)
                }
                if let found = includingRevision ? KeychainGate.sync(stored) : stored() { return found }
                return (try local?(provider), nil)
            }
            guard let credential else {
                return (.failure(.signedOut(provider.signInHint)), nil)
            }
            var snapshot = try await Self.snapshot(for: provider, key: credential.key, region: credential.region)
            snapshot.source = credential.source
            let revision = includingRevision ? addedAt.map {
                Revision(addedAt: $0, key: credential.key, region: credential.region)
            } : nil
            return (.success(snapshot), revision)
        } catch let error as ProviderError {
            return (.failure(error), nil)
        } catch {
            return (.failure(.unreachable), nil)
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

    private static let miniMaxEndpointCache = GenerationCache<MiniMaxEndpointKey, Bool>(
        limit: maxMiniMaxEndpointEntries,
        ttl: miniMaxEndpointTTL
    )

    static func resetMiniMaxEndpointCache() {
        miniMaxEndpointCache.removeAll()
    }

    private enum MiniMaxLegacyError: Error {
        case endpointMissing
    }

    static func minimaxSnapshot(key: String, region: String?, now: Date = .now) async throws -> QuotaSnapshot {
        let cacheKey = MiniMaxEndpointKey(keyHash: TokenroomHTTP.sha256Hex(key), isChina: CodingPlanEndpoint.isChina(region))
        let generation = TokenroomHTTP.sessionGeneration

        if miniMaxEndpointCache.value(for: cacheKey, generation: generation, now: now) == true {
            do {
                return try await minimaxCodingPlan(key: key, region: region, distinguishMissingEndpoint: true)
            } catch MiniMaxLegacyError.endpointMissing {
                miniMaxEndpointCache.remove(for: cacheKey)
                return try await probeMiniMaxTokenPlanFirst(
                    key: key, region: region, cacheKey: cacheKey, generation: generation, now: now, codingPlanMissing: true
                )
            } catch let error as ProviderError {
                switch error {
                case .rateLimited, .unreachable:
                    throw error
                case .expired:
                    miniMaxEndpointCache.remove(for: cacheKey)
                    throw error
                case .notEntitled, .parse, .noActiveLimit, .signedOut:
                    miniMaxEndpointCache.remove(for: cacheKey)
                    return try await probeMiniMaxTokenPlanFirst(key: key, region: region, cacheKey: cacheKey, generation: generation, now: now)
                }
            } catch {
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
        now: Date,
        codingPlanMissing: Bool = false
    ) async throws -> QuotaSnapshot {
        let request = TokenroomHTTP.request(CodingPlanEndpoint.minimaxRemains(region: region, legacy: false), token: key)
        let (data, response) = try await TokenroomHTTP.data(for: request)
        if codingPlanMissing || ![404, 405].contains(response.statusCode) {
            try TokenroomHTTP.check(response, provider: .minimax)
            do {
                let snapshot = try MiniMaxParser.snapshot(from: data)
                miniMaxEndpointCache.remove(for: cacheKey)
                return snapshot
            } catch ProviderError.parse {
            } catch let notIncluded as ProviderError {
                guard case .notEntitled = notIncluded else { throw notIncluded }
                let snapshot = try await minimaxCodingPlan(key: key, region: region, otherwise: notIncluded)
                if TokenroomHTTP.sessionGeneration == generation {
                    miniMaxEndpointCache.store(true, for: cacheKey, generation: generation, at: now)
                }
                return snapshot
            }
        }
        let snapshot = try await minimaxCodingPlan(key: key, region: region)
        if TokenroomHTTP.sessionGeneration == generation {
            miniMaxEndpointCache.store(true, for: cacheKey, generation: generation, at: now)
        }
        return snapshot
    }

    private static func minimaxCodingPlan(
        key: String,
        region: String?,
        otherwise: ProviderError? = nil,
        distinguishMissingEndpoint: Bool = false
    ) async throws -> QuotaSnapshot {
        let request = TokenroomHTTP.request(CodingPlanEndpoint.minimaxRemains(region: region, legacy: true), token: key)
        let (data, response) = try await TokenroomHTTP.data(for: request)
        if let otherwise, [404, 405].contains(response.statusCode) { throw otherwise }
        if distinguishMissingEndpoint, [404, 405].contains(response.statusCode) {
            throw MiniMaxLegacyError.endpointMissing
        }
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
