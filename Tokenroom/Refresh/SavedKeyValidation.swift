import Foundation

struct SavedKeyValidation: Sendable {
    enum Outcome: Sendable {
        case reading(QuotaSnapshot)
        case limited(RetryWait)
    }

    private let provider: Provider
    private let keyHash: String
    private let region: String?
    private let savedAt: Date
    private let outcome: Outcome

    static func save(_ credential: APIKeyCredential, for provider: Provider, in keys: APIKeyStore,
                     warning: String?, outcome: Outcome?) throws -> SavedKeyValidation? {
        let savedAt = Date.now
        try keys.save(credential.key, for: provider, region: credential.region, warning: warning, now: savedAt)
        guard provider.usesAPIKey, let outcome, warning == nil else { return nil }
        return SavedKeyValidation(provider: provider, keyHash: TokenroomHTTP.sha256Hex(credential.key),
                                  region: credential.region, savedAt: savedAt, outcome: outcome)
    }

    func fetch(using client: APIKeyClient, lastChecked: Date?, reach: TokenroomHTTP.Reach, now: @escaping @MainActor @Sendable () -> Date)
        async -> (Result<QuotaSnapshot, ProviderError>, Date?) {
        await TimeLimit.run(client.fetchBudget, otherwise: (.failure(.unreachable), nil)) {
            if provider == client.provider, await matches(client.keys) {
                let date = await now()
                switch outcome {
                case .reading(let snapshot) where snapshot.provider == provider &&
                    snapshot.fetchedAt > (lastChecked ?? .distantPast) &&
                    (0..<client.fetchBudget).contains(date.timeIntervalSince(snapshot.fetchedAt)):
                    return (.success(snapshot), nil)
                case .limited(let wait) where wait.holds(at: date):
                    return (.failure(.rateLimited(until: wait.until)), wait.recordedAt)
                default: break
                }
            }
            guard !Task.isCancelled else { return (.failure(.unreachable), nil) }
            let result = await TokenroomHTTP.$reach.withValue(reach) { await client.fetch() }
            return (result, nil)
        }
    }

    private func matches(_ keys: APIKeyStore) async -> Bool {
        await BlockingIO.run {
            guard let key = keys.key(for: provider), TokenroomHTTP.sha256Hex(key) == keyHash,
                  let metadata = keys.metadata(for: provider) else { return false }
            return metadata.addedAt == savedAt && metadata.region == region
        }
    }
}
