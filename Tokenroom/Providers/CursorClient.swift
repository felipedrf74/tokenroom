import Foundation

struct CursorClient: ProviderClient {
    var provider: Provider { .cursor }
    var readToken: @Sendable () throws -> String = { try CredentialReaders.cursorAccessToken() }
    var tokenAfterRefusal: @Sendable (String) -> String? = { CredentialReaders.cursorTokenAfterRefusal(of: $0) }

    func credentialsChanged() {
        CredentialReaders.forgetCursorRefusal()
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let readToken = self.readToken
        let tokenAfterRefusal = self.tokenAfterRefusal
        do {
            let token = try await BlockingIO.run { try readToken() }
            do {
                return .success(try await usage(token))
            } catch ProviderError.expired(let hint) {
                guard let saved = await BlockingIO.run({ tokenAfterRefusal(token) }) else {
                    throw ProviderError.expired(hint)
                }
                return .success(try await usage(saved))
            }
        } catch let error as ProviderError {
            return .failure(error)
        } catch {
            return .failure(.unreachable)
        }
    }

    private func usage(_ token: String) async throws -> QuotaSnapshot {
        let url = PhoneSignIn.Cursor.usageURL
        let data = try await TokenroomHTTP.post(
            url,
            token: token,
            headers: ["Connect-Protocol-Version": "1"],
            provider: .cursor
        )
        CredentialReaders.clearCursorRefusal(for: token)
        return try CursorParser.snapshot(from: data)
    }
}
