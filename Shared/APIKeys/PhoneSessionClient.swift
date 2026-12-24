import Foundation
import os

struct PhoneSessionClient: Sendable {
    typealias Send = @Sendable (URLRequest) async -> Result<QuotaSnapshot, ProviderError>
    typealias Request = @Sendable (Provider, String) -> URLRequest?

    static let notAllowed = "Couldn't start a session for this provider."
    static let needsSignIn = "Couldn't refresh this session. Sign in again."
    static let clientRefused = "Couldn't refresh this session: the provider turned down this sign-in. Sign in again, or read this plan on a Mac."
    static let cantRead = "Couldn't read this plan's usage with this sign-in."

    var provider: Provider
    var store: PhoneSessionStore
    var allowlist: Set<Provider> = PhoneConnect.productionAllowlist
    var request: Request = { PhoneSignIn.usageRequest(provider: $0, accessToken: $1) }
    var send: Send

    func fetch(now: Date = .now) async -> Result<QuotaSnapshot, ProviderError> {
        guard allowlist.contains(provider) else { return .failure(.signedOut(Self.notAllowed)) }
        guard let endpoint = request(provider, "")?.url, TokenroomRedirectPolicy.isSecureEndpoint(endpoint) else {
            return .failure(.unreachable)
        }
        let store = store
        let owner = PhoneSignIn.sessionOwner(for: provider)
        let access = await BlockingIO.run { () -> Result<PhoneSession, ProviderError> in
            switch store.lookup(for: owner) {
            case .unreadable:
                return .failure(.unreachable)
            case .found(let metadata) where metadata.state == .ready:
                guard let session = store.session(for: owner) else { return .failure(.unreachable) }
                return .success(session)
            default:
                return .failure(.signedOut(Self.needsSignIn))
            }
        }
        let session: PhoneSession
        switch access {
        case .success(let ready): session = ready
        case .failure(let error): return .failure(error)
        }
        if let expiresAt = session.expiresAt, expiresAt.timeIntervalSince(now) <= PhoneSessionRefresher.usableSlack {
            return .failure(.expired(Self.needsSignIn))
        }
        guard var request = request(provider, session.accessToken), request.url == endpoint else { return .failure(.unreachable) }
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(TokenroomIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return await send(request)
    }

    static func live(_ provider: Provider) -> Send {
        live(provider, secondaryBudget: CodexResetCredits.defaultSecondaryBudget, now: Date.init)
    }

    static func live(_ provider: Provider, secondaryBudget: TimeInterval, now: @escaping @Sendable () -> Date = Date.init) -> Send {
        { request in
            do {
                let (data, response) = try await TokenroomHTTP.data(for: request)
                if response.statusCode == 403 {
                    return .failure(provider == .grokBot ? .unreachable : .notEntitled(cantRead))
                }
                try TokenroomHTTP.check(response, provider: provider)
                let timestamp = now()
                var snapshot = try PhoneSignIn.snapshot(provider: provider, from: data, fetchedAt: timestamp)
                if provider == .openai, let banked = snapshot.banked {
                    snapshot.banked?.expiries = await CodexResetCredits.expiries(
                        count: banked.available,
                        request: PhoneSignIn.codexResetCreditsRequest(matching: request),
                        accountKey: PhoneSignIn.codexAccountScope(from: request),
                        now: timestamp,
                        secondaryBudget: secondaryBudget
                    )
                }
                return .success(snapshot)
            } catch let error as ProviderError {
                return .failure(error)
            } catch {
                return .failure(.parse)
            }
        }
    }
}

struct PhoneSessionReader: Sendable {
    var client: PhoneSessionClient
    var refresher: PhoneSessionRefresher

    enum Check: Sendable {
        case result(Result<QuotaSnapshot, ProviderError>)
        case deferred
    }

    func read(now: Date = .now) async -> Result<QuotaSnapshot, ProviderError> {
        switch await check(now: now, deadline: nil) {
        case .result(let result): return result
        case .deferred: return .failure(.unreachable)
        }
    }

    func check(now: Date, deadline: ContinuousClock.Instant?) async -> Check {
        let provider = PhoneSignIn.sessionOwner(for: client.provider)
        let renewal = await refresher.renewIfNeeded(provider, now: now, deadline: deadline)
        if let failure = failure(for: renewal) { return failure }
        if let deadline, ContinuousClock().now >= deadline { return .deferred }
        let result = await client.fetch(now: now)
        guard case .failure(.expired) = result else { return .result(result) }
        let forced = await refresher.renewIfNeeded(provider, now: now, force: true, deadline: deadline)
        if let failure = failure(for: forced) { return failure }
        if forced == .refreshed || forced == .recovered {
            if let deadline, ContinuousClock().now >= deadline { return .deferred }
            let retry = await client.fetch(now: now)
            if case .failure(.expired) = retry { return .result(.failure(.expired(PhoneSessionClient.needsSignIn))) }
            return .result(retry)
        }
        let outcome = forced == .notDue ? renewal : forced
        if outcome == .unavailable || outcome == .preflightFailed { return .result(.failure(.unreachable)) }
        return .result(.failure(.expired(PhoneSessionClient.needsSignIn)))
    }

    private func failure(for outcome: PhoneSessionRefresher.Outcome) -> Check? {
        switch outcome {
        case .deferred: .deferred
        case .rejected, .noSession: .result(.failure(.signedOut(PhoneSessionClient.needsSignIn)))
        case .clientRefused: .result(.failure(.signedOut(PhoneSessionClient.clientRefused)))
        case .pendingWrite, .unreadable: .result(.failure(.unreachable))
        default: nil
        }
    }
}

actor PhoneSessionRefresher {
    enum Grant: Sendable, Equatable {
        case granted(PhoneSession)
        case rejected
        case clientRefused
        case temporaryRefusal(until: Date)
        case notDispatched
        case unavailable
    }

    enum Outcome: String, Sendable, Equatable {
        case notAllowed
        case noSession
        case notDue
        case deferred
        case preflightFailed = "preflight-failed"
        case refreshed
        case rejected
        case clientRefused = "client-refused"
        case unavailable
        case unreadable
        case pendingWrite
        case recovered
    }

    static let lead: TimeInterval = 180
    static let usableSlack: TimeInterval = 60
    static let writeAttempts = 3

    typealias Post = @Sendable (Provider, PhoneSession) async -> Grant

    private let store: PhoneSessionStore
    private let allowlist: Set<Provider>
    private let post: Post
    private var pending: [Provider: PhoneSession] = [:]
    private var flights: [Provider: Task<Outcome, Never>] = [:]
    private var replacing: Set<Provider> = []
    private var forcedAt: [Provider: Date] = [:]
    static let forcedRenewalSpacing: TimeInterval = 3600
    static let retrySpacing: TimeInterval = 60
    private static let exchangeBudget: Duration = .seconds(15)
    private var pendingRefusals: [Provider: PhoneRenewalReceipt] = [:]
    private let logger = Logger(subsystem: "app.tokenroom.ios", category: "session")

    init(store: PhoneSessionStore, allowlist: Set<Provider> = PhoneConnect.productionAllowlist, post: @escaping Post) {
        self.store = store
        self.allowlist = allowlist
        self.post = post
    }

    func drain() async {
        for flight in flights.values {
            _ = await flight.value
        }
    }

    func renewIfNeeded(_ provider: Provider, now: Date = .now, force: Bool = false,
                       deadline: ContinuousClock.Instant? = nil) async -> Outcome {
        let owner = PhoneSignIn.sessionOwner(for: provider)
        guard allowlist.contains(provider), allowlist.contains(owner) else { return .notAllowed }
        guard !replacing.contains(owner) else { return .notDue }
        if let flight = flights[owner] {
            return await flight.value
        }
        let flight = Task { await self.renew(owner, now: now, force: force, deadline: deadline) }
        flights[owner] = flight
        let outcome = await flight.value
        flights[owner] = nil
        if outcome != .notDue && outcome != .noSession {
            logger.notice("\(owner.rawValue, privacy: .public) \(outcome.rawValue, privacy: .public)")
        }
        return outcome
    }

    private func renew(_ provider: Provider, now: Date, force: Bool, deadline: ContinuousClock.Instant?) async -> Outcome {
        let store = store
        if let grant = pending[provider] {
            return await storeGrant(grant, for: provider)
        }
        let metadata: PhoneSessionMetadata
        switch await BlockingIO.run({ store.lookup(for: provider) }) {
        case .none: return .noSession
        case .unreadable: return .unreadable
        case .found(let found): metadata = found
        }
        switch metadata.state {
        case .exchanging:
            return await recover(provider, metadata: metadata, now: now)
        case .rejected:
            return metadata.clientRefused == true ? .clientRefused : .rejected
        case .ready:
            if let retryAt = metadata.retryAt, retryAt > now { return .unavailable }
        }
        if force, let last = forcedAt[provider], (0..<Self.forcedRenewalSpacing).contains(now.timeIntervalSince(last)) {
            return .notDue
        }
        guard let session = await BlockingIO.run({ store.session(for: provider) }) else { return .unreadable }
        if !force {
            guard let expiresAt = session.expiresAt, expiresAt.timeIntervalSince(now) <= Self.lead else { return .notDue }
        }
        let exchangeID = UUID()
        let failure = await BlockingIO.run { () -> Outcome? in
            guard store.canReplace(provider) else { return .preflightFailed }
            let exchanging = PhoneSessionMetadata(addedAt: metadata.addedAt, state: .exchanging, exchangeID: exchangeID)
            if let deadline, ContinuousClock().now.duration(to: deadline) < Self.exchangeBudget { return .deferred }
            guard store.update(exchanging, for: provider) else { return .preflightFailed }
            return nil
        }
        if let failure { return failure }
        if let deadline, ContinuousClock().now.duration(to: deadline) < Self.exchangeBudget {
            let restored = await restore(PhoneRenewalReceipt(exchangeID: exchangeID, retryAt: now), for: provider)
            return restored == .unavailable ? .deferred : restored
        }
        let answer = await post(provider, session)
        if force && answer != .notDispatched { forcedAt[provider] = now }
        switch answer {
        case .rejected:
            await BlockingIO.run { store.markRejected(for: provider, now: now) }
            return .rejected
        case .clientRefused:
            await BlockingIO.run { store.markRejected(for: provider, now: now, clientRefused: true) }
            return .clientRefused
        case .temporaryRefusal(let until):
            let retryAt = force ? max(until, now.addingTimeInterval(Self.forcedRenewalSpacing)) : until
            return await restore(PhoneRenewalReceipt(exchangeID: exchangeID, retryAt: retryAt), for: provider)
        case .notDispatched:
            let retryAt = now.addingTimeInterval(Self.retrySpacing)
            return await restore(PhoneRenewalReceipt(exchangeID: exchangeID, retryAt: retryAt), for: provider)
        case .unavailable:
            return .unavailable
        case .granted(var grant):
            if grant.refreshToken.isEmpty {
                grant.refreshToken = session.refreshToken
            }
            pending[provider] = grant
            return await storeGrant(grant, for: provider)
        }
    }

    private func restore(_ receipt: PhoneRenewalReceipt, for provider: Provider) async -> Outcome {
        let store = store
        let stored = await BlockingIO.run {
            for _ in 0..<Self.writeAttempts {
                if store.setState(.ready, for: provider, exchangeID: receipt.exchangeID, retryAt: receipt.retryAt) {
                    store.clearReceipt(for: provider)
                    return true
                }
            }
            try? store.saveReceipt(receipt, for: provider)
            return false
        }
        pendingRefusals[provider] = stored ? nil : receipt
        return stored ? .unavailable : .pendingWrite
    }

    private func storeGrant(_ grant: PhoneSession, for provider: Provider) async -> Outcome {
        let store = store
        for _ in 0..<Self.writeAttempts {
            let stored = await BlockingIO.run { store.saveRecovery(grant, for: provider) && store.finishFromRecovery(for: provider) }
            if stored {
                pending[provider] = nil
                return .refreshed
            }
        }
        return .pendingWrite
    }

    func replace(_ provider: Provider, with session: PhoneSession?, now: Date = .now) async throws {
        replacing.insert(provider)
        defer { replacing.remove(provider) }
        if let flight = flights[provider] {
            _ = await flight.value
        }
        let store = store
        if let session {
            try await BlockingIO.run {
                try store.clearRecovery(for: provider)
                try store.save(session, for: provider, now: now)
            }
        } else {
            try await BlockingIO.run { try store.remove(for: provider) }
        }
        pending[provider] = nil
        forcedAt[provider] = nil
        pendingRefusals[provider] = nil
        if provider == .openai {
            CodexResetCredits.reset()
        }
        await BlockingIO.run { store.clearReceipt(for: provider) }
    }

    func recover(_ provider: Provider, now: Date = .now) async -> Outcome {
        let store = store
        if let flight = flights[provider] { return await flight.value }
        if pending[provider] != nil { return .pendingWrite }
        switch await BlockingIO.run({ store.lookup(for: provider) }) {
        case .none: return .noSession
        case .unreadable: return .unreadable
        case .found(let metadata):
            guard metadata.state == .exchanging else { return .noSession }
            return await recover(provider, metadata: metadata, now: now)
        }
    }

    private func recover(_ provider: Provider, metadata: PhoneSessionMetadata, now: Date) async -> Outcome {
        let store = store
        if let exchangeID = metadata.exchangeID {
            var receipt = pendingRefusals[provider]
            if receipt?.exchangeID != exchangeID {
                do {
                    receipt = try await BlockingIO.run { try store.receipt(for: provider) }
                } catch {
                    return .unreadable
                }
            }
            if let receipt, receipt.exchangeID == exchangeID {
                return await restore(receipt, for: provider)
            }
        }
        switch await BlockingIO.run({ store.recoveryLookup(for: provider) }) {
        case .found:
            break
        case .none:
            await BlockingIO.run { store.markRejected(for: provider, now: now) }
            return .rejected
        case .unreadable:
            return .unreadable
        }
        return await BlockingIO.run({ store.finishFromRecovery(for: provider) }) ? .recovered : .pendingWrite
    }
}
