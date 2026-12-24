import Foundation

struct OpenAIClient: ProviderClient {
    var provider: Provider { .openai }
    static let defaultSecondaryBudget: TimeInterval = CodexResetCredits.defaultSecondaryBudget
    var secondaryBudget: TimeInterval = defaultSecondaryBudget
    var now: @Sendable () -> Date = Date.init
    var loadAuth: @Sendable (_ replacing: String?) async throws -> CredentialReaders.CodexAuth = { replacing in
        if let replacing {
            return try await LoginSession.shared.codex(replacing: replacing)
        }
        return try await LoginSession.shared.codex()
    }

    static func resetExpiryCache() {
        CodexResetCredits.reset()
    }

    func credentialsChanged() {
        Self.resetExpiryCache()
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        do {
            let auth = try await loadAuth(nil)
            let snapshot = try await usage(auth)
            return .success(snapshot)
        } catch let error as ProviderError {
            return .failure(error)
        } catch {
            return .failure(.unreachable)
        }
    }

    private func usage(_ auth: CredentialReaders.CodexAuth) async throws -> QuotaSnapshot {
        do {
            return try await usageReading(auth)
        } catch ProviderError.expired {
            let fresh = try await loadAuth(auth.accessToken)
            guard fresh.accessToken != auth.accessToken else {
                throw ProviderError.expired(Provider.openai.expiredHint)
            }
            return try await usageReading(fresh)
        }
    }

    private func usageReading(_ auth: CredentialReaders.CodexAuth) async throws -> QuotaSnapshot {
        var headers = [
            "OpenAI-Beta": "codex-1",
            "originator": "Tokenroom",
        ]
        if let accountID = auth.accountID {
            headers["ChatGPT-Account-ID"] = accountID
        }
        let data = try await TokenroomHTTP.get(
            PhoneSignIn.Codex.usageURL,
            token: auth.accessToken,
            headers: headers,
            provider: .openai
        )
        let timestamp = now()
        var snapshot = try OpenAIParser.snapshot(from: data, fetchedAt: timestamp)
        if let banked = snapshot.banked {
            snapshot.banked?.expiries = await CodexResetCredits.expiries(
                count: banked.available,
                request: PhoneSignIn.codexResetCreditsRequest(accessToken: auth.accessToken, accountID: auth.accountID),
                accountKey: PhoneSignIn.codexAccountScope(accountID: auth.accountID, accessToken: auth.accessToken),
                now: timestamp,
                secondaryBudget: secondaryBudget
            )
        }
        return snapshot
    }
}
