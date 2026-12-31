import Foundation

struct SavedKeyValidation: Sendable {
    enum Outcome: Sendable {
        case reading(QuotaSnapshot)
        case limited(RetryWait)
    }

    private let provider: Provider
    private let revision: APIKeyClient.Revision
    private let previousRevision: APIKeyClient.Revision?
    private let outcome: Outcome

    static func save(_ credential: APIKeyCredential, for provider: Provider, in keys: APIKeyStore,
                     warning: String?, outcome: Outcome?) throws -> SavedKeyValidation? {
        let previous: APIKeyClient.Revision?
        if case .limited = outcome, provider.usesAPIKey {
            previous = storedRevision(in: keys, provider: provider)
        } else {
            previous = nil
        }
        let savedAt = Date.now
        try keys.save(credential.key, for: provider, region: credential.region, warning: warning, now: savedAt)
        guard provider.usesAPIKey, let outcome, warning == nil else { return nil }
        let revision = APIKeyClient.Revision(addedAt: savedAt, key: credential.key, region: credential.region)
        let sameKey = previous?.keyHash == revision.keyHash && previous?.region == revision.region
        return SavedKeyValidation(provider: provider, revision: revision, previousRevision: sameKey ? previous : nil, outcome: outcome)
    }

    static func fetch(using client: APIKeyClient, validation: SavedKeyValidation?, readingRevision: APIKeyClient.Revision?,
                      lastChecked: Date?, reach: TokenroomHTTP.Reach, now: @escaping @MainActor @Sendable () -> Date)
        async -> (Result<QuotaSnapshot, ProviderError>, APIKeyClient.Revision?, RetryWait?) {
        await TimeLimit.run(client.fetchBudget, otherwise: (.failure(.unreachable), nil, nil)) {
            if let validation, validation.provider == client.provider, await validation.matches(client.keys) {
                let date = await now()
                switch validation.outcome {
                case .reading(let snapshot) where snapshot.provider == client.provider &&
                    snapshot.fetchedAt > (lastChecked ?? .distantPast) &&
                    (0..<client.fetchBudget).contains(date.timeIntervalSince(snapshot.fetchedAt)):
                    return (.success(snapshot), validation.revision, nil)
                case .limited(let wait) where wait.holds(at: date):
                    let sameKey = readingRevision != nil &&
                        (readingRevision == validation.previousRevision || readingRevision == validation.revision)
                    return (.failure(.rateLimited(until: wait.until)), sameKey ? validation.revision : nil, wait)
                default: break
                }
            }
            guard !Task.isCancelled else { return (.failure(.unreachable), nil, nil) }
            let fetched = await TokenroomHTTP.$reach.withValue(reach) { await client.fetch(includingRevision: true) }
            return (fetched.result, fetched.revision, nil)
        }
    }

    private func matches(_ keys: APIKeyStore) async -> Bool {
        await BlockingIO.run {
            Self.storedRevision(in: keys, provider: provider) == revision
        }
    }

    private static func storedRevision(in keys: APIKeyStore, provider: Provider) -> APIKeyClient.Revision? {
        KeychainGate.sync {
            guard let key = keys.key(for: provider), let metadata = keys.metadata(for: provider) else { return nil }
            return APIKeyClient.Revision(addedAt: metadata.addedAt, key: key, region: metadata.region)
        }
    }
}
