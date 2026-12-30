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
    private let matchingSince: Date?
    private let outcome: Outcome
    var previousAttempt: Date?

    static func save(_ credential: APIKeyCredential, for provider: Provider, in keys: APIKeyStore,
                     warning: String?, outcome: Outcome?) throws -> SavedKeyValidation? {
        let keyHash = TokenroomHTTP.sha256Hex(credential.key)
        var matchingSince: Date?
        if case .limited = outcome, provider.usesAPIKey {
            matchingSince = matchingRevision(in: keys, provider: provider, keyHash: keyHash, region: credential.region)
        }
        let savedAt = Date.now
        try keys.save(credential.key, for: provider, region: credential.region, warning: warning, now: savedAt)
        guard provider.usesAPIKey, let outcome, warning == nil else { return nil }
        return SavedKeyValidation(provider: provider, keyHash: keyHash,
                                  region: credential.region, savedAt: savedAt, matchingSince: matchingSince, outcome: outcome)
    }

    func covers(_ reading: QuotaSnapshot?) -> Bool {
        guard let reading, reading.provider == provider, reading.source == nil,
              let matchingSince, let previousAttempt else { return false }
        return matchingSince <= previousAttempt && previousAttempt <= reading.fetchedAt
    }

    func fetch(using client: APIKeyClient, lastChecked: Date?, reach: TokenroomHTTP.Reach, now: @escaping @MainActor @Sendable () -> Date)
        async -> (Result<QuotaSnapshot, ProviderError>, RetryWait?) {
        await TimeLimit.run(client.fetchBudget, otherwise: (.failure(.unreachable), nil)) {
            if provider == client.provider, await matches(client.keys) {
                let date = await now()
                switch outcome {
                case .reading(let snapshot) where snapshot.provider == provider &&
                    snapshot.fetchedAt > (lastChecked ?? .distantPast) &&
                    (0..<client.fetchBudget).contains(date.timeIntervalSince(snapshot.fetchedAt)):
                    return (.success(snapshot), nil)
                case .limited(let wait) where wait.holds(at: date):
                    return (.failure(.rateLimited(until: wait.until)), wait)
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
            Self.matchingRevision(in: keys, provider: provider, keyHash: keyHash, region: region) == savedAt
        }
    }

    private static func matchingRevision(in keys: APIKeyStore, provider: Provider, keyHash: String, region: String?) -> Date? {
        KeychainGate.sync {
            guard let key = keys.key(for: provider), TokenroomHTTP.sha256Hex(key) == keyHash,
                  let metadata = keys.metadata(for: provider), metadata.region == region else { return nil }
            return metadata.addedAt
        }
    }
}
