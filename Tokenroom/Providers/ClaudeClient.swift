import Foundation

struct ClaudeClient: ProviderClient {
    var provider: Provider { .claude }
    var bridge: ClaudeStatusLineBridge = .standard
    var readDirect: (@Sendable () async throws -> QuotaSnapshot)?
    let state = ClaudeClientState()

    static let bridgeFreshness: TimeInterval = 5 * 60
    static let bridgeMaxAge: TimeInterval = 6 * 3600
    static let directReuse: TimeInterval = 30 * 60
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let now = Date()
        let reading = await currentReading(now: now)
        let last = state.lastDirect
        if let reading, now.timeIntervalSince(reading.at) < Self.bridgeFreshness,
           let last, now.timeIntervalSince(last.fetchedAt) < Self.directReuse,
           let answer = state.bridgeAnswer(reading, now: now) {
            return .success(answer)
        }
        if let wait = state.wait, wait.holds(at: now) {
            if let answer = state.bridgeAnswer(reading, now: now) {
                return .success(answer)
            }
            return .failure(.rateLimited(until: wait.until))
        }
        do {
            let direct = try await directUsage()
            state.recordDirect(direct)
            return .success(state.bridgeAnswer(reading, now: now) ?? direct)
        } catch {
            let failure = error as? ProviderError ?? .unreachable
            if case .rateLimited(let until) = failure {
                state.block(until: ProviderStatus.clampedRetry(until, now: now), at: now)
            }
            if let answer = state.bridgeAnswer(reading, now: now) {
                return .success(answer)
            }
            return .failure(failure)
        }
    }

    func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot? {
        let now = Date()
        guard let reading = await currentReading(now: now), reading.at > (previous?.fetchedAt ?? .distantPast) else { return nil }
        return state.bridgeAnswer(reading, previous: previous, now: now, allowReuse: false)
    }

    func credentialsChanged() {
        state.forgetDirect()
    }

    private func currentReading(now: Date) async -> ClaudeBridgeReading? {
        let bridge = self.bridge
        let firstRead = state.claimUpgrade()
        let reading = await BlockingIO.run { () -> ClaudeBridgeReading? in
            if firstRead {
                bridge.upgrade()
            }
            return bridge.reading()
        }
        guard let reading, now.timeIntervalSince(reading.at) < Self.bridgeMaxAge else { return nil }
        return reading
    }

    static func merged(_ direct: QuotaSnapshot, with reading: ClaudeBridgeReading?, now: Date = .now) -> QuotaSnapshot? {
        combined(direct, reading, now: now)
    }

    static func combined(
        _ direct: QuotaSnapshot?, _ reading: ClaudeBridgeReading?, now: Date = .now,
        prior: QuotaSnapshot? = nil, allowReuse: Bool = false
    ) -> QuotaSnapshot? {
        guard let reading, reading.at > (direct?.fetchedAt ?? .distantPast), !reading.weeklyHasReset(now: now) else { return nil }
        let fresh = reading.windows(now: now)
        guard !fresh.isEmpty else { return nil }
        let baseline = direct ?? prior
        let fetchedAt = baseline?.fetchedAt ?? .distantPast
        let recent = now.timeIntervalSince(fetchedAt) < directReuse
        let detailReadAt = direct?.fetchedAt ?? prior.flatMap { $0.fetchedAtIsFromBridge ? nil : $0.fetchedAt }
        let detailIsRecent = detailReadAt.map { now.timeIntervalSince($0) < directReuse } ?? false
        var merged = baseline ?? QuotaSnapshot(provider: .claude, usedPercent: 0, resetsAt: nil, fetchedAt: reading.at, primaryTitle: "", windows: [])
        for window in prior?.windows ?? [] where window.observationSource == "claudeBridge" {
            guard let at = window.observedAt, at > fetchedAt else { continue }
            if let index = merged.windows.firstIndex(where: { $0.id == window.id }) {
                if at > (merged.windows[index].observedAt ?? fetchedAt) { merged.windows[index] = window }
            } else {
                merged.windows.append(window)
            }
        }
        var updated = Set<String>()
        for var update in fresh {
            if let index = merged.windows.firstIndex(where: { $0.id == update.id }) {
                guard merged.windows[index].applyObservation(used: update.usedPercent, reset: update.resetsAt,
                                                             at: reading.at, source: "claudeBridge", fetchedAt: fetchedAt) else { continue }
            } else {
                update.observedAt = reading.at
                update.observationSource = "claudeBridge"
                merged.windows.append(update)
            }
            updated.insert(update.id)
        }
        guard !updated.isEmpty || allowReuse else { return nil }
        merged.windows.removeAll { window in
            if let reset = window.resetsAt, reset <= now { return true }
            if let at = window.observedAt, window.observationSource == "claudeBridge" {
                return now.timeIntervalSince(at) >= bridgeMaxAge
            }
            return !recent
        }
        guard let latest = merged.windows.compactMap(\.observedAt).max() else { return nil }
        merged.banked = direct?.banked?.current(at: latest, measuredAt: fetchedAt)
        if !detailIsRecent {
            merged.extra = nil
            for index in merged.windows.indices { merged.windows[index].parts = nil }
        }
        if let weekly = merged.windows.firstIndex(where: { $0.id == "weekly" }), weekly > 0 {
            merged.windows.insert(merged.windows.remove(at: weekly), at: 0)
        }
        guard let primary = merged.windows.first else { return nil }
        merged.usedPercent = primary.usedPercent
        merged.resetsAt = primary.resetsAt
        merged.primaryTitle = primary.title
        if merged.windows.allSatisfy({ updated.contains($0.id) }) {
            merged.fetchedAt = reading.at
        } else if let prior {
            merged.fetchedAt = max(fetchedAt, prior.fetchedAt)
        }
        merged.source = "bridge"
        return merged
    }

    private func directUsage() async throws -> QuotaSnapshot {
        if let readDirect { return try await readDirect() }
        let auth = try await LoginSession.shared.claude()
        do {
            return try await usage(with: auth)
        } catch ProviderError.expired {
            let fresh = try await LoginSession.shared.claude(replacing: auth.accessToken)
            guard fresh.accessToken != auth.accessToken else {
                throw ProviderError.expired(Provider.claude.expiredHint)
            }
            return try await usage(with: fresh)
        }
    }

    private func usage(with auth: CredentialReaders.ClaudeAuth) async throws -> QuotaSnapshot {
        guard !auth.accessToken.isEmpty, !auth.isExpired else {
            throw ProviderError.expired(Provider.claude.expiredHint)
        }
        let userAgent = await BlockingIO.run { CredentialReaders.claudeUserAgent() }
        let data = try await TokenroomHTTP.get(
            Self.usageURL,
            token: auth.accessToken,
            headers: [
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": userAgent,
                "x-app": "cli",
            ],
            provider: .claude
        )
        return try ClaudeParser.snapshot(from: data)
    }
}

private extension QuotaSnapshot {
    var fetchedAtIsFromBridge: Bool {
        windows.contains { $0.observationSource == "claudeBridge" && $0.observedAt == fetchedAt }
    }
}

final class ClaudeClientState: @unchecked Sendable {
    private let lock = NSLock()
    private var _lastDirect: QuotaSnapshot?
    private var lastBridge: QuotaSnapshot?
    private var canRestoreBridge = true
    private var _wait: RetryWait?
    private var _upgraded = false

    var lastDirect: QuotaSnapshot? {
        lock.withLock { _lastDirect }
    }

    var wait: RetryWait? {
        lock.withLock { _wait }
    }

    var blockedUntil: Date? { wait?.until }

    func restoreBridge(from previous: QuotaSnapshot) {
        lock.withLock {
            guard canRestoreBridge, _lastDirect == nil, previous.provider == .claude,
                  previous.windows.contains(where: { $0.observationSource == "claudeBridge" && $0.observedAt != nil }) else { return }
            lastBridge = previous
            canRestoreBridge = false
        }
    }

    func bridgeAnswer(
        _ reading: ClaudeBridgeReading?, previous: QuotaSnapshot? = nil, now: Date, allowReuse: Bool = true
    ) -> QuotaSnapshot? {
        if let previous { restoreBridge(from: previous) }
        return lock.withLock {
            guard let answer = ClaudeClient.combined(_lastDirect, reading, now: now, prior: lastBridge, allowReuse: allowReuse) else { return nil }
            lastBridge = answer
            canRestoreBridge = false
            return answer
        }
    }

    func recordDirect(_ snapshot: QuotaSnapshot) {
        lock.withLock {
            _lastDirect = snapshot
            lastBridge = nil
            _wait = nil
        }
    }

    func block(until date: Date, at now: Date = .now) {
        lock.withLock { _wait = RetryWait(until: date, recordedAt: now) }
    }

    func forgetDirect() {
        lock.withLock {
            _lastDirect = nil
            lastBridge = nil
            canRestoreBridge = false
            _wait = nil
        }
    }

    func claimUpgrade() -> Bool {
        lock.withLock {
            defer { _upgraded = true }
            return !_upgraded
        }
    }
}
