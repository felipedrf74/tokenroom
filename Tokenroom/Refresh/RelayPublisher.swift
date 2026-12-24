import CloudKit
import Foundation
import Observation
import os

protocol RelayCloud: Sendable {
    func accountStatus() async throws -> CKAccountStatus
    func accountFingerprint() async throws -> String
    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws
    func publishHistory(sourceID: String, history: RelayHistory) async throws
    func alertPreferences() async throws -> AlertPreferences?
    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution
    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool
    func saveAlert(_ alert: UsageAlert) async throws -> Bool
    func pruneEvents(now: Date) async throws
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws
    func resetZone() async
    func liveDemand() async throws -> LiveDemand?
}

extension RelayCloud {
    func liveDemand() async throws -> LiveDemand? { nil }
}

extension CloudRelay: RelayCloud {}

@Observable
@MainActor
final class RelayPublisher {
    enum State: Equatable {
        case unavailable
        case off
        case waiting
        case noAccount
        case sent(Date)
        case failed(String, Retry)
        case paused(String)
    }

    enum Retry: Equatable {
        case at(Date)
        case nextCheck
    }

    enum Keys {
        static let enabled = "relayEnabled"
        static let sourceID = "relaySourceID"
        static let label = "relayLabel"
        static let preferencesBase = "alertPreferencesBase"
        static let prunedAt = "eventsPrunedAt"
        static let publishedHistoryHashes = "relayPublishedHistoryHashes"
        static let demandAsked = "liveDemandAsked"
    }

    nonisolated static let minimumInterval = RelayPublishPolicy.minimumInterval
    nonisolated static let connectionRetry: TimeInterval = 15

    private var link = ICloudLink() {
        didSet { if oldValue.need != nil, canLook { onLookable?() } }
    }

    var state: State {
        guard relay != nil else { return .unavailable }
        guard isEnabled else { return .off }
        switch link.need {
        case .account: return .noAccount
        case .action(let message): return .paused(message)
        case .entitlement: return .unavailable
        case nil: break
        }
        if let failure = link.failure { return .failed(failure.message, failure.retry) }
        return link.sentAt.map(State.sent) ?? .waiting
    }
    @ObservationIgnored var onLookable: (() -> Void)?
    @ObservationIgnored var onTurnedOn: (() -> Void)?
    @ObservationIgnored var uptime: () -> ContinuousClock.Instant = { .now }
    var lastSent: Date? {
        policy.lastSent
    }

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.enabled)
            if isEnabled, !oldValue, let relay {
                forgetWhatWasSent()
                link.turnedOn()
                onLookable?()
                lastHistoryHour = nil
                lastHistoryHash = nil
                preferencesCache = nil
                defaults.removeObject(forKey: Keys.publishedHistoryHashes)
                Task {
                    await relay.resetZone()
                    onTurnedOn?()
                }
            }
        }
    }

    var label: String {
        didSet {
            defaults.set(label, forKey: Keys.label)
            forgetWhatWasSent()
        }
    }

    var sharedLabel: String {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Mac" : name
    }

    let sourceID: String
    private let relay: (any RelayCloud)?
    private let defaults: UserDefaults
    private let iCloudBudget: TimeInterval
    private let maintenanceBudget: TimeInterval
    private var policy = RelayPublishPolicy()
    private var sentChecks: [String: Date] = [:]
    private var sentServed: [String: Date] = [:]
    private var sentUntil: Date?
    private var accountGeneration = 0
    @ObservationIgnored private(set) var demandAsked = false
    private var activeUntil: Date?
    private var preferencesCache: (preferences: AlertPreferences?, readAt: Date)?
    private var pruneRetryAt: Date?
    private var lastHistoryHour: Date?
    private var lastHistoryHash: String?
    private var cachedAccountFingerprint: String?
    private var waitBeforeTheNotice: (account: String, wait: ICloudLink.Wait)?
    private var forgets = 0
    private var loggedAccount = false
    private let logger = Logger(subsystem: TokenroomIdentity.bundleID, category: "relay")

    convenience init(defaults: UserDefaults = .standard, containerIdentifier: String? = RelayAvailability.containerIdentifier) {
        self.init(defaults: defaults, cloud: containerIdentifier.map { CloudRelay(containerIdentifier: $0, zoneDeletion: RelayZoneDeletion(defaults: defaults),
                                                     zoneArchive: RelayZoneArchive.defaultURL(containerIdentifier: $0).map(RelayZoneArchive.init)) })
    }

    init(defaults: UserDefaults, cloud: (any RelayCloud)?, iCloudBudget: TimeInterval = 20, maintenanceBudget: TimeInterval = 120) {
        self.defaults = defaults
        self.iCloudBudget = iCloudBudget
        self.maintenanceBudget = maintenanceBudget
        if let existing = defaults.string(forKey: Keys.sourceID) {
            sourceID = existing
        } else {
            sourceID = "src-\(UUID().uuidString.lowercased())"
            defaults.set(sourceID, forKey: Keys.sourceID)
        }
        label = defaults.string(forKey: Keys.label) ?? "Mac"
        relay = cloud
        demandAsked = defaults.bool(forKey: Keys.demandAsked)
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
    }

    var isAvailable: Bool {
        relay != nil
    }

    func nextPublishDate(_ envelope: RelayEnvelope, now: Date) -> Date? {
        guard canLook, link.refusal == nil || link.refusal?.payload != envelope.materialHash else { return nil }
        var dates = [retryDate(now: now)]
        if let live = liveSendDate(envelope, now: now) {
            dates.append(live)
        } else if policy.hasChanges(envelope) || sentChecks != Self.checks(envelope) {
            dates += [policy.nextSendDate(envelope, now: now), activitySendDate(envelope, now: now)]
        }
        guard let due = dates.compactMap({ $0 }).min() else { return nil }
        let spaced = link.refusal.flatMap { $0.payload == nil ? nil : $0.at.addingTimeInterval(RelayPublishPolicy.statusInterval) }
        return [due, link.heldUntil(at: now), spaced].compactMap { $0 }.max()
    }

    private func retryDate(now: Date) -> Date? {
        guard link.retryAt != nil else { return nil }
        return max(link.heldUntil(at: now) ?? now, spacedDate(now: now))
    }

    private func spacedDate(now: Date) -> Date {
        guard let lastSent = policy.lastSent, lastSent <= now else { return now }
        return lastSent.addingTimeInterval(RelayPublishPolicy.statusInterval)
    }

    private func liveSendDate(_ envelope: RelayEnvelope, now: Date) -> Date? {
        guard let live = envelope.live else { return nil }
        let answering = !live.served.isEmpty && live.served != sentServed
        let fresher = live.isLive(at: now) && sentChecks != Self.checks(envelope)
        let renewed = live.isLive(at: now) && live.until.map { until in
            sentUntil.map { until.timeIntervalSince($0) >= LiveDemand.renewal / 2 } ?? true
        } == true
        guard answering || fresher || renewed else { return nil }
        guard let lastSent = policy.lastSent, lastSent <= now else { return now }
        return max(now, lastSent.addingTimeInterval(RelayPublishPolicy.liveSpacing))
    }

    var canLook: Bool { relay != nil && isEnabled && link.need == nil }

    func canSend(now: Date) -> Bool { canLook && !isHeld(at: now) }

    private func isHeld(at now: Date) -> Bool { link.heldUntil(at: now) != nil }

    func liveDemand(now: Date = .now) async -> LiveDemand?? {
        guard let relay, canSend(now: now) else { return nil }
        let generation = accountGeneration
        let attempt = attempt(at: now)
        do {
            let demand = try await askICloud(at: now) { try await relay.liveDemand() }
            if demand != nil, !demandAsked, generation == accountGeneration {
                demandAsked = true
                defaults.set(true, forKey: Keys.demandAsked)
            }
            return .some(demand)
        } catch {
            heedWait(error, attempt: attempt, generation: generation)
            return nil
        }
    }

    private static func checks(_ envelope: RelayEnvelope) -> [String: Date] {
        Dictionary(envelope.providers.map { ($0.id, $0.checkedAt ?? $0.fetchedAt ?? .distantPast) },
                   uniquingKeysWith: { first, _ in first })
    }

    func publish(_ envelope: RelayEnvelope, force: Bool = false, now: Date = .now) async {
        guard let relay, isEnabled else { return }
        if isHeld(at: now), !force { return }
        let liveDue = liveSendDate(envelope, now: now).map { $0 <= now } ?? false
        let activityDue = activitySendDate(envelope, now: now).map { $0 <= now } ?? false
        let retryDue = !link.isWell && spacedDate(now: now) <= now
        guard liveDue || activityDue || retryDue || policy.isDue(envelope, force: force, now: now) else { return }

        let sourceID = sourceID
        let label = sharedLabel
        let generation = accountGeneration
        var envelope = envelope
        let forgetsBefore = forgets
        let linkBefore = link
        let attempt = attempt(at: now)
        do {
            if link.need == .account {
                let status = try await iCloud { try await relay.accountStatus() }
                switch status {
                case .available: break
                case .noAccount: return
                case .restricted, .temporarilyUnavailable:
                    if generation == accountGeneration { link.require(.action(RelayErrorPolicy.unusableAccount(status) ?? "Couldn't reach iCloud.")) }
                    return
                case .couldNotDetermine: throw NoAnswer()
                @unknown default: throw NoAnswer()
                }
            }
            guard isEnabled else { return }
            if generation != accountGeneration { envelope.live = envelope.live.map { _ in RelayLive() } }
            let sending = envelope
            try await askICloud(at: now) { try await relay.publish(sourceID: sourceID, kind: "mac", label: label, envelope: sending) }
            logger.notice("relay sent \(envelope.providers.count, privacy: .public) providers")
            if !loggedAccount, let fingerprint = await accountFingerprint(relay, attempt: attempt, generation: generation) {
                loggedAccount = generation == accountGeneration
                logger.notice("relay account \(fingerprint, privacy: .private)")
            }
            guard generation == accountGeneration else { return }
            policy.didSend(envelope, at: now)
            sentChecks = Self.checks(envelope)
            sentServed = envelope.live?.served ?? [:]
            sentUntil = envelope.live?.until
            if forgets != forgetsBefore {
                policy.reset()
            }
            link.accepted(at: now, since: linkBefore)
        } catch {
            handle(error, attempt: attempt, generation: generation, payload: envelope.materialHash)
        }
    }

    private func accountFingerprint(_ relay: any RelayCloud, attempt: Attempt, generation: Int) async -> String? {
        do {
            let fingerprint = try await iCloud { try await relay.accountFingerprint() }
            guard generation == accountGeneration else { return nil }
            cachedAccountFingerprint = fingerprint
            return fingerprint
        } catch {
            heedWait(error, attempt: attempt, generation: generation)
            return nil
        }
    }

    var triesOnReturn: Bool { link.triesOnReturn }

    func connectionReturned(isProven: Bool = false) { link.networkReturned(isProven: isProven) }

    func didWake() { link.woke() }

    func providersChanged() {
        forgetWhatWasSent()
    }

    func noteActivity(now: Date = .now) {
        activeUntil = now.addingTimeInterval(RelayPublishPolicy.activityWindow)
    }

    private func activitySendDate(_ envelope: RelayEnvelope, now: Date) -> Date? {
        guard let activeUntil, activeUntil > now, policy.hasChanges(envelope) else { return nil }
        guard let lastSent = policy.lastSent, lastSent <= now else { return now }
        return max(now, lastSent.addingTimeInterval(RelayPublishPolicy.activityInterval))
    }

    func accountChanged() {
        accountGeneration += 1
        forgetWhatWasSent()
        if let account = cachedAccountFingerprint, let wait = link.asked { waitBeforeTheNotice = (account, wait) }
        link = ICloudLink()
        pruneRetryAt = nil
        if demandAsked {
            demandAsked = false
            defaults.removeObject(forKey: Keys.demandAsked)
        }
        sentServed = [:]
        sentUntil = nil
        lastHistoryHour = nil
        lastHistoryHash = nil
        cachedAccountFingerprint = nil
        preferencesCache = nil
        loggedAccount = false
    }

    private func forgetWhatWasSent() {
        policy.reset()
        forgets += 1
    }

    func isHistoryDue(now: Date) -> Bool {
        canSend(now: now) && lastHistoryHour != UsageHistory.hourStart(now)
    }

    func publishHistory(_ history: RelayHistory, now: Date = .now) async {
        guard let relay, isEnabled, !history.series.isEmpty else { return }
        if isHeld(at: now) { return }
        let hour = UsageHistory.hourStart(now)
        guard lastHistoryHour != hour else { return }
        let generation = accountGeneration
        let attempt = attempt(at: now)
        let digest = history.contentDigest()
        if let digest, lastHistoryHash == digest {
            lastHistoryHour = hour
            return
        }
        var savedHashes = defaults.dictionary(forKey: Keys.publishedHistoryHashes) as? [String: String] ?? [:]
        var fingerprint = cachedAccountFingerprint
        if let digest, !savedHashes.isEmpty {
            if fingerprint == nil { fingerprint = await accountFingerprint(relay, attempt: attempt, generation: generation) }
            if let fingerprint, savedHashes[fingerprint] == digest {
                lastHistoryHash = digest
                lastHistoryHour = hour
                return
            }
        }
        guard isEnabled, generation == accountGeneration, !isHeld(at: now) else { return }
        let sourceID = sourceID
        let forgetsBefore = forgets
        do {
            try await askICloud(at: now) { try await relay.publishHistory(sourceID: sourceID, history: history) }
            if forgets == forgetsBefore, generation == accountGeneration {
                lastHistoryHour = hour
                lastHistoryHash = digest
                if let digest {
                    if fingerprint == nil { fingerprint = await accountFingerprint(relay, attempt: attempt, generation: generation) }
                    if let fingerprint {
                        savedHashes[fingerprint] = digest
                        defaults.set(savedHashes, forKey: Keys.publishedHistoryHashes)
                    }
                }
            }
        } catch {
            handle(error, attempt: attempt, generation: generation)
        }
    }

    private var preferencesBase: AlertPreferences? {
        get { defaults.data(forKey: Keys.preferencesBase).flatMap { try? RelayEnvelope.decoder.decode(AlertPreferences.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? RelayEnvelope.encoder.encode($0) }, forKey: Keys.preferencesBase) }
    }

    var hasSharedAlertPreferences: Bool {
        preferencesBase != nil
    }

    func syncAlertPreferences(local: AlertPreferences, now: Date = .now) async -> AlertPreferences {
        guard let relay, isEnabled else { return local }
        if isHeld(at: now) { return local }
        let generation = accountGeneration
        let attempt = attempt(at: now)
        let base = preferencesBase
        let hasLocalEdits = base != nil ? !local.sameChoices(as: base) : local.updatedAt != nil
        if !hasLocalEdits {
            let remote: AlertPreferences?
            if local.sameChoices(as: base), let cached = preferencesCache, (0..<(30 * 60)).contains(now.timeIntervalSince(cached.readAt)) {
                remote = cached.preferences
            } else {
                do {
                    remote = try await askICloud(at: now) { try await relay.alertPreferences() }
                    preferencesCache = (remote, now)
                } catch {
                    handle(error, attempt: attempt, generation: generation)
                    return local
                }
            }
            let resolution = AlertPreferencesSync.resolve(base: base, local: local, remote: remote)
            guard resolution.needsPublish else {
                preferencesBase = remote ?? resolution.preferences
                return resolution.preferences
            }
        }
        guard isEnabled else { return local }
        do {
            let saved = try await askICloud(at: now) { try await relay.syncAlertPreferences(base: base, local: local) }
            preferencesBase = saved.preferences
            preferencesCache = (saved.preferences, now)
            return saved.preferences
        } catch {
            handle(error, attempt: attempt, generation: generation)
            return local
        }
    }

    func sendAlerts(_ alerts: [UsageAlert], now: Date = .now) async -> AlertLedger.Delivery {
        guard let relay, isEnabled else { return .init() }
        if isHeld(at: now) { return .init() }
        let generation = accountGeneration
        let attempt = attempt(at: now)
        return await Self.send(alerts, wentOutOnANeighbouringDay: { alert in
            try await self.askICloud(at: now) { try await relay.wentOutOnANeighbouringDay(alert, now: now) }
        }, save: { alert in
            let created = try await self.askICloud(at: now) { try await relay.saveAlert(alert) }
            self.logger.notice("relay alert sent \(alert.kind.rawValue, privacy: .public) \(alert.level, privacy: .public)")
            return created
        }, stops: { error in
            self.handle(error, attempt: attempt, generation: generation).stopsBatch
        }, continues: {
            self.isEnabled
        })
    }

    static func send(_ alerts: [UsageAlert], wentOutOnANeighbouringDay: (UsageAlert) async throws -> Bool,
                     save: (UsageAlert) async throws -> Bool, stops: (Error) -> Bool,
                     continues: () -> Bool = { true }) async -> AlertLedger.Delivery {
        var delivery = AlertLedger.Delivery()
        for alert in alerts {
            guard continues() else { break }
            do {
                if try await wentOutOnANeighbouringDay(alert) {
                    delivery.saved.append(alert.id)
                    delivery.announced.insert(alert.id)
                    continue
                }
                guard continues() else { break }
                if try await !save(alert) {
                    delivery.announced.insert(alert.id)
                }
                delivery.saved.append(alert.id)
            } catch {
                if stops(error) { break }
            }
        }
        return delivery
    }

    static let pruneRetry: TimeInterval = 3600

    func pruneEventsIfDue(now: Date = .now) async {
        guard let relay, isEnabled else { return }
        if isHeld(at: now) { return }
        if let pruneRetryAt, pruneRetryAt > now, pruneRetryAt.timeIntervalSince(now) <= Self.pruneRetry { return }
        if let pruned = defaults.object(forKey: Keys.prunedAt) as? Date, (0..<86_400).contains(now.timeIntervalSince(pruned)) { return }
        let generation = accountGeneration
        let attempt = attempt(at: now)
        do {
            try await askICloud(at: now, within: maintenanceBudget) { try await relay.pruneEvents(now: now) }
            defaults.set(now, forKey: Keys.prunedAt)
            pruneRetryAt = nil
        } catch is CancellationError {
            return
        } catch {
            if generation == accountGeneration { pruneRetryAt = now.addingTimeInterval(Self.pruneRetry) }
            logger.error("relay pruning failed: \(String(describing: error), privacy: .public)")
            heedWait(error, attempt: attempt, generation: generation)
        }
    }

    func sendTestAlert(now: Date = .now) async {
        guard let relay, isEnabled, !link.isAsked(at: now) else { return }
        let generation = accountGeneration
        let attempt = attempt(at: now)
        let body = "Test alert from \(sharedLabel). Usage alerts will look like this."
        do {
            try await askICloud(at: now) {
                try await relay.saveEvent(
                    id: "evt-test-\(Int(now.timeIntervalSince1970))",
                    provider: "tokenroom",
                    level: 0,
                    title: "Tokenroom",
                    body: body,
                    resetsAt: nil,
                    kind: "test",
                    key: "test"
                )
            }
            logger.notice("relay test alert sent")
        } catch {
            handle(error, attempt: attempt, generation: generation)
        }
    }

    private struct NoAnswer: Error {}

    private struct Attempt {
        let at: Date
        let started: ContinuousClock.Instant

        func answered(at instant: ContinuousClock.Instant) -> Date {
            let elapsed = started.duration(to: instant).components
            return at.addingTimeInterval(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        }
    }

    private func attempt(at now: Date) -> Attempt { Attempt(at: now, started: uptime()) }

    private func askICloud<T: Sendable>(at now: Date, within budget: TimeInterval? = nil, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        if let relay, let (account, wait) = waitBeforeTheNotice {
            if wait.holds(at: now) {
                let generation = accountGeneration
                let current = try await iCloud { try await relay.accountFingerprint() }
                guard generation == accountGeneration else { throw CancellationError() }
                cachedAccountFingerprint = current
                waitBeforeTheNotice = nil
                if current == account { throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: wait.until.timeIntervalSince(now)]) }
            } else {
                waitBeforeTheNotice = nil
            }
        }
        return try await iCloud(within: budget, work)
    }

    private func iCloud<T: Sendable>(within budget: TimeInterval? = nil, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let result = await TimeLimit.run(budget ?? iCloudBudget, otherwise: Result<T, any Error>.failure(NoAnswer())) {
            do {
                return .success(try await work())
            } catch {
                return .failure(error)
            }
        }
        if case .failure(let error) = result, error is NoAnswer, Task.isCancelled {
            throw CancellationError()
        }
        return try result.get()
    }

    private func heedWait(_ error: Error, attempt: Attempt, generation: Int) {
        guard let error = error as? CKError,
              error.retryAfterSeconds != nil || [.requestRateLimited, .zoneBusy, .serviceUnavailable].contains(error.code) else { return }
        handle(error, attempt: attempt, generation: generation)
    }

    @discardableResult
    private func handle(_ error: Error, attempt: Attempt, generation: Int, payload: Int? = nil) -> RelayErrorPolicy.Outcome {
        logger.error("relay failed: \(String(describing: error), privacy: .public)")
        let from = attempt.at, now = attempt.answered(at: uptime())
        let lostUntil = now.addingTimeInterval(link.nextLostDelay), lostMessage = "Couldn't reach iCloud. Trying again soon."
        let outcome: RelayErrorPolicy.Outcome = error is NoAnswer
            ? .retry(after: link.nextLostDelay, message: lostMessage)
            : RelayErrorPolicy.outcome(for: error, defaultRetry: Self.minimumInterval, networkRetry: link.nextLostDelay)
        guard generation == accountGeneration else { return outcome }
        switch outcome {
        case .noAccount:
            link.require(.account)
        case .paused(let message):
            lastHistoryHour = nil
            lastHistoryHash = nil
            defaults.removeObject(forKey: Keys.publishedHistoryHashes)
            link.require(.action(message))
        case .retry(_, let message) where error is NoAnswer || RelayErrorPolicy.isConnectionFailure(error):
            link.lose(message, from: from, until: lostUntil)
        case .retry(let after, let message):
            let delay = after.isFinite && after > 0 ? max(RelayPublishPolicy.statusInterval, after) : Self.minimumInterval
            link.ask(message, from: from, until: now.addingTimeInterval(delay))
        case .unavailable:
            link.require(.entitlement)
        case .cancelled:
            if !Task.isCancelled { link.lose(lostMessage, from: from, until: lostUntil) }
        case .failed(let message):
            link.refuse(.init(message: message, payload: payload, at: now))
        }
        return outcome
    }

    var statusText: String {
        switch state {
        case .unavailable:
            "iPhone sync needs the signed download. This copy is signed on this Mac."
        case .off:
            "Off"
        case .waiting:
            "On · waiting for the first reading"
        case .noAccount:
            "Couldn't reach iCloud. Sign in to iCloud on this Mac."
        case .sent(let date):
            "On · sent \(RelativeTime.ago(date))"
        case .failed(let message, _), .paused(let message):
            message
        }
    }
}
