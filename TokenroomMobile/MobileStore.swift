import CloudKit
import Foundation
import Observation
import UserNotifications
import os

struct MobileRelayReads: Sendable {
    var accountStatus: @Sendable () async throws -> CKAccountStatus
    var contents: @Sendable () async throws -> CloudRelay.Contents
    var sources: (@Sendable ([String]) async throws -> CloudRelay.SourceRead)? = nil
    var liveSources: (@Sendable ([String]) async throws -> CloudRelay.SourceRead)? = nil
    var pushContents: (@Sendable () async throws -> CloudRelay.Contents)? = nil
    var requestLive: (@Sendable (String, Date, Date) async throws -> Void)? = nil
    var releaseLive: (@Sendable (String, Date) async throws -> Void)? = nil
}

@MainActor
private final class MobileCredentialDiscovery<Value: Sendable> {
    private struct Flight {
        let id = UUID()
        let generation: UUID
        let task: Task<Value, Never>
    }

    private var generation = UUID()
    private var flight: Flight?

    func invalidate() { generation = UUID() }

    func read(within budget: TimeInterval, operation: @escaping @Sendable () async -> Value) async -> Value? {
        let current: Flight
        if let flight {
            current = flight
        } else {
            current = Flight(generation: generation, task: Task { await operation() })
            flight = current
        }
        let result = await TimeLimit.run(budget, otherwise: Optional<Value>.none) {
            await current.task.value
        }
        guard let result else { return nil }
        if flight?.id == current.id { flight = nil }
        guard !Task.isCancelled, current.generation == generation else { return nil }
        return result
    }
}

@Observable
@MainActor
final class MobileStore {
    enum RelayPhase: Equatable {
        case idle
        case loading
        case ready
        case unavailable
        case noAccount
        case failed(String)
    }

    struct Reading: Identifiable, Equatable {
        var provider: RelayProvider
        var source: String
        var history: [String: UsageHistory]
        var pace: Pace?
        var origin: CollectorKind
        var sourceID: String?
        var collectorSeenAt: Date?
        var cloudConfirmedAt: Date?

        var id: String { provider.id }

        init(_ item: ReadingCache.Item, now: Date = .now) {
            provider = item.provider
            source = item.source
            history = item.history
            pace = ReadingAssembler.pace(for: item, now: now)
            origin = item.resolvedOrigin
            sourceID = item.sourceID
        }

        func tier(at date: Date) -> ReadingFreshness.Tier {
            ReadingFreshness.tier(provider, now: date)
        }

        func collectorIsSilent(at date: Date) -> Bool {
            origin != .thisPhone && ReadingFreshness.collectorSilent(since: collectorSeenAt, now: date)
        }

        var silenceIsConfirmed: Bool {
            guard let collectorSeenAt, let cloudConfirmedAt else { return false }
            return ReadingFreshness.collectorSilent(since: collectorSeenAt, now: cloudConfirmedAt)
        }
    }

    enum Keys {
        static let sourceID = "relaySourceID"
        static let sampleMode = "sampleMode"
        static let onboarded = "onboarded"
        static let budgets = "budgets"
        static let budgetReferences = BudgetReferencePreferences.referencesKey
        static let published = "relayPublished"
        static let publishedHistoryHashes = "relayPublishedHistoryHashes"
        static let alertPreferences = "alertPreferences"
        static let alertPreferencesShared = "alertPreferencesShared"
        static let alertPreferencesBase = "alertPreferencesBase"
        static let prunedAt = "eventsPrunedAt"
        static let alertsFiltered = "alertSubscriptionFiltered"
        static let unclaimedAlerts = "unclaimedAlerts"
        static let keyedProviders = "keyedProviders"
        static let sessionProviders = "sessionProviders"
        static let sessionNotOnPlan = "sessionNotOnPlan"
        static let followedTimeZone = "followedTimeZone"
    }

    static let localLabel = "This iPhone"
    static let foregroundInterval: TimeInterval = 60
    static let passWait: TimeInterval = 120
    static let backgroundTaskID = "app.tokenroom.refresh"
    static let backgroundInterval: TimeInterval = 30 * 60
    static let liveInterval: TimeInterval = 2 * 60
    static let connectionRetry: TimeInterval = 15

    private(set) var relayPhase: RelayPhase = .idle
    private(set) var relaySources: [CloudRelay.Source] = []
    private(set) var relayHistories: [String: RelayHistory] = [:]
    private(set) var localStatuses: [Provider: ProviderStatus] = [:]
    private(set) var localCheckedAt: [Provider: Date] = [:]
    private var storedReadings: [Reading] = []
    private var presentationNow = Date.now
    var readings: [Reading] {
        storedReadings.compactMap { reading in
            guard let provider = ReadingFreshness.present(reading.provider, fallback: lastRefresh ?? .distantPast, now: presentationNow) else { return nil }
            var result = reading
            result.provider = provider
            result.pace = ReadingAssembler.pace(for: .init(provider: provider, source: reading.source, history: reading.history, origin: reading.origin), now: presentationNow)
            result.collectorSeenAt = reading.sourceID.flatMap { id in relaySources.first { $0.id == id }?.envelope?.checkedAt }
            result.cloudConfirmedAt = cloudReadAt
            return result
        }
    }
    private(set) var disconnected: [Reading] = []
    private(set) var lastRefresh: Date?
    private(set) var isRefreshing = false
    private(set) var liveState: LiveState = .off
    @ObservationIgnored private var liveRequestedAt: Date?
    @ObservationIgnored private var liveRetryAt: Date?
    @ObservationIgnored private var liveSessionStart: Date?
    private(set) var keyedProviders: [Provider] = []
    private(set) var sessionProviders: [Provider] = []
    private(set) var refusedSessions: Set<Provider> = []
    private(set) var pausedSessions: Set<Provider> = []
    var localProviders: [Provider] {
        Provider.allCases.filter { keyedProviders.contains($0) || sessionProviders.contains($0) }
    }
    private(set) var coverage: [PhoneConnect.CoveringSource] = []
    let connectOnIPhone: Bool

    var relayIsInThisBuild: Bool {
        relay != nil || relayReads != nil
    }

    var relayUnavailableText: String {
        relayIsInThisBuild ? "Tokenroom can't access iCloud." : "This build can't use iCloud."
    }

    var canSignInOnIPhone: Bool {
        connectOnIPhone && sessions != nil
    }

    var xConnections: [Provider] {
        let known = Set(localProviders + relaySources.flatMap { source in
            (source.envelope?.providers ?? []).compactMap { Provider(rawValue: $0.id) }
        } + storedReadings.compactMap { Provider(rawValue: $0.id) })
        return XSubscription.connections.filter(known.contains)
    }

    var xUsageChoice: XSubscription.Choice {
        didSet {
            defaults.set(xUsageChoice.relayValue, forKey: XSubscription.preferenceKey)
            rebuild()
            Task { await publish(now: .now) }
        }
    }

    var sampleMode: Bool {
        didSet {
            defaults.set(sampleMode, forKey: Keys.sampleMode)
            rebuild()
        }
    }

    var hasOnboarded: Bool {
        didSet { defaults.set(hasOnboarded, forKey: Keys.onboarded) }
    }

    var widgetArrangement: WidgetArrangement {
        didSet {
            guard widgetArrangement != oldValue else { return }
            widgetArrangement.save(to: defaults)
            widgetArrangementReload?.cancel()
            guard allowsExternalEffects else { return }
            widgetArrangementReload = Task { [weak self] in
                guard let settle = self?.widgetArrangementSettle else { return }
                try? await Task.sleep(for: settle)
                guard !Task.isCancelled, let self else { return }
                self.widgetArrangementReload = nil
                self.platformEffects.reloadWidgets()
            }
        }
    }
    static let widgetArrangementSettle: Duration = .seconds(1.5)
    @ObservationIgnored var widgetArrangementSettle: Duration = MobileStore.widgetArrangementSettle

    func flushWidgetArrangementReload() {
        guard let pending = widgetArrangementReload else { return }
        pending.cancel()
        widgetArrangementReload = nil
        guard allowsExternalEffects else { return }
        platformEffects.reloadWidgets()
    }
    @ObservationIgnored private var widgetArrangementReload: Task<Void, Never>?

    var alertPreferences: AlertPreferences {
        didSet {
            guard alertPreferences != oldValue, !stampingPreferences else { return }
            if !adoptingPreferences, !followingTimeZone {
                stampingPreferences = true
                alertPreferences.touch()
                stampingPreferences = false
            }
            if let data = try? JSONEncoder().encode(alertPreferences) {
                defaults.set(data, forKey: Keys.alertPreferences)
            }
            guard !adoptingPreferences else { return }
            defaults.set(false, forKey: Keys.alertPreferencesShared)
            let choicesChanged = !followingTimeZone
            Task {
                await shareAlertPreferences()
                if choicesChanged {
                    await prepareNotifications()
                }
            }
        }
    }
    @ObservationIgnored private var adoptingPreferences = false
    @ObservationIgnored private var stampingPreferences = false
    @ObservationIgnored private var followingTimeZone = false

    let keys: APIKeyStore
    let allowsExternalEffects: Bool
    var hasPersistentStorage: Bool { directory != nil }
    var preferencesDefaults: UserDefaults { defaults }
    var widgetReloadCount: Int { WidgetReloadLog.count(defaults: defaults) }
    var syncHealth: SyncHealth { SyncHealth.load(from: defaults) }
    @ObservationIgnored var liveRefreshInterval: TimeInterval = MobileStore.liveInterval
    var presentationBoundaries: [Date] {
        storedReadings.flatMap { ReadingFreshness.boundaries(of: $0.provider, fallback: lastRefresh ?? .distantPast) }
    }
    var drivesDeviceServices: Bool {
        #if DEBUG
        allowsExternalEffects && !UsageScenario.isActive
        #else
        allowsExternalEffects
        #endif
    }
    let sessions: PhoneSessionStore?
    private let refresher: PhoneSessionRefresher?
    @ObservationIgnored private let sessionSend: @Sendable (Provider) -> PhoneSessionClient.Send
    let sourceID: String
    @ObservationIgnored private let notificationScheduler: @MainActor @Sendable (UNNotificationRequest) async throws -> Void
    @ObservationIgnored private let platformEffects: MobilePlatformEffects
    @ObservationIgnored private let claimOverride: (@MainActor @Sendable (UsageAlert, Date) async -> Claim)?
    private let relay: CloudRelay?
    private let relayReads: MobileRelayReads?
    private let defaults: UserDefaults
    private let history: PhoneHistory
    @ObservationIgnored private var credentials: PhoneCredentials?
    @ObservationIgnored private var changingCredentials = false
    private let cacheURL: URL?
    private var publishPolicy = RelayPublishPolicy()
    private var lastHistoryHour: Date?
    private var lastHistoryHash: String?
    @ObservationIgnored private var cachedAccountFingerprint: String?
    @ObservationIgnored private var lastSavedCache: ReadingCache?
    @ObservationIgnored private var changesGivenOut = 0
    private var rateLimitedUntil: [Provider: Date] = [:]
    private let keyGate: KeyFetchGate
    private let credentialDiscoveryBudget: TimeInterval
    @ObservationIgnored private let keyDiscovery = MobileCredentialDiscovery<[Provider: APIKeyStore.Lookup]>()
    @ObservationIgnored private let sessionDiscovery = MobileCredentialDiscovery<[Provider: PhoneSessionStore.Lookup]>()
    private var relayRetryAt: Date?
    private var relayConnectionFailed = false
    @ObservationIgnored private var relayRecovery: Task<Void, Never>?
    private var cloudReadAt: Date?
    private var relaySnapshot: ReadingCache.RelaySnapshot?
    private var alertLedger: AlertLedger
    @ObservationIgnored private var ownRecord: RelayEnvelope?
    @ObservationIgnored private var retainedDeviceReadings: [RelayProvider] = []
    @ObservationIgnored private var keysRead = false
    @ObservationIgnored private var subscriptionsCurrent = false
    @ObservationIgnored private var relayReadOnce = false
    @ObservationIgnored private var relayGeneration = UUID()
    @ObservationIgnored private var cacheGeneration: String?
    private enum RelayReadMode: Int {
        case none = 0
        case push = 1
        case full = 2
    }

    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var queued: Task<Void, Never>?
    @ObservationIgnored private var queuedReadsKeys = false
    @ObservationIgnored private var queuedRelayMode: RelayReadMode = .none
    @ObservationIgnored private var queuedNow: Date?
    @ObservationIgnored private var lastKeyRefresh: Date?
    @ObservationIgnored private var sharingPreferences: Task<Void, Never>?
    @ObservationIgnored private var shareAgain = false
    @ObservationIgnored private var preferencesSharedAt: Date?
    @ObservationIgnored private var lastHandoverRunOuts: [String: Date] = [:]
    @ObservationIgnored private var lastHandoverChecks: [String: Date] = [:]
    @ObservationIgnored private var queuedManual = false
    @ObservationIgnored private var localFailedAt: [Provider: Date] = [:]
    @ObservationIgnored private var liveActivityUpdate: Task<Void, Never>?
    private let directory: URL?
    private let logger = Logger(subsystem: TokenroomIdentity.bundleID, category: "store")

    init(
        defaults: UserDefaults = AppGroup.defaults,
        containerIdentifier: String? = RelayAvailability.containerIdentifier,
        keys: APIKeyStore = APIKeyStore(accessGroup: AppGroup.keychainGroup),
        directory: URL? = AppGroup.containerURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        connectOnIPhone: Bool = PhoneConnect.isEnabled(),
        notificationScheduler: @escaping @MainActor @Sendable (UNNotificationRequest) async throws -> Void = {
            try await UNUserNotificationCenter.current().add($0)
        },
        claimAlert: (@MainActor @Sendable (UsageAlert, Date) async -> Claim)? = nil,
        allowsExternalEffects: Bool = true,
        platformEffects: MobilePlatformEffects = .system,
        launchDefaults: UserDefaults = .standard,
        sessions: PhoneSessionStore? = PhoneSessionAvailability.store(),
        sessionSend: @escaping @Sendable (Provider) -> PhoneSessionClient.Send = PhoneSessionClient.live,
        sessionRenew: @escaping PhoneSessionRefresher.Post = { await PhoneSignInClient().renew($0, $1) },
        relayReads: MobileRelayReads? = nil,
        credentialDiscoveryBudget: TimeInterval = TokenroomHTTP.fetchBudget
    ) {
        self.defaults = defaults
        xUsageChoice = XSubscription.Choice(defaults: defaults)
        self.allowsExternalEffects = allowsExternalEffects
        cacheGeneration = PhoneCacheAccess.generation(in: defaults)
        self.notificationScheduler = notificationScheduler
        self.platformEffects = platformEffects
        self.relayReads = relayReads
        self.credentialDiscoveryBudget = credentialDiscoveryBudget
        claimOverride = claimAlert
        self.connectOnIPhone = connectOnIPhone
        let sessions = connectOnIPhone && allowsExternalEffects ? sessions : nil
        self.sessions = sessions
        self.sessionSend = sessionSend
        refresher = sessions.map { PhoneSessionRefresher(store: $0, post: sessionRenew) }
        if allowsExternalEffects { platformEffects.setWatchConnectAvailable(connectOnIPhone) }
        self.keys = keys
        keyGate = allowsExternalEffects ? platformEffects.makeKeyFetchGate(defaults) : KeyFetchGate(defaults: defaults, lockDirectory: nil)
        if let existing = defaults.string(forKey: Keys.sourceID) {
            sourceID = existing
        } else {
            sourceID = "src-\(UUID().uuidString.lowercased())"
            defaults.set(sourceID, forKey: Keys.sourceID)
        }
        relay = containerIdentifier.map { CloudRelay(containerIdentifier: $0, zoneDeletion: RelayZoneDeletion(defaults: defaults),
                                                     zoneArchive: RelayZoneArchive.defaultURL(containerIdentifier: $0).map(RelayZoneArchive.init)) }
        relayPhase = relay == nil && relayReads == nil ? .unavailable : .idle
        history = PhoneHistory(directory: directory)
        self.directory = directory
        alertLedger = AlertLedger.load(from: directory)
        alertPreferences = defaults.data(forKey: Keys.alertPreferences).flatMap { try? JSONDecoder().decode(AlertPreferences.self, from: $0) } ?? AlertPreferences()
        cacheURL = directory?.appendingPathComponent(ReadingCache.fileName)
        sampleMode = defaults.bool(forKey: Keys.sampleMode)
        hasOnboarded = defaults.bool(forKey: Keys.onboarded)
        widgetArrangement = WidgetArrangement.load(from: defaults)
        #if DEBUG
        let arguments = launchDefaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if let sample = arguments[Keys.sampleMode] as? String { sampleMode = sample == "YES" }
        if let onboarded = arguments[Keys.onboarded] as? String { hasOnboarded = onboarded == "YES" }
        #endif
        keyedProviders = (defaults.array(forKey: Keys.keyedProviders) as? [String] ?? []).compactMap(Provider.init(rawValue:))
        let savedSessions = (defaults.array(forKey: Keys.sessionProviders) as? [String] ?? []).compactMap(Provider.init(rawValue:))
        sessionProviders = sessions == nil ? [] : savedSessions.filter { PhoneConnect.productionAllowlist.contains($0) }
        if sessions == nil {
            defaults.removeObject(forKey: Keys.sessionProviders)
        } else if sessionProviders != savedSessions {
            defaults.set(sessionProviders.map(\.rawValue), forKey: Keys.sessionProviders)
        }
        if prepareCredentials() { showCachedReadings() }
    }

    func refresh(force: Bool = false, includeKeys: Bool = true, includeRelay: Bool = true, forPush: Bool = false, manual: Bool = false, now fixedNow: Date? = nil) async {
        guard allowsExternalEffects else { return }
        let now = fixedNow ?? .now
        guard prepareCredentials() else { return }
        if manual, relayConnectionFailed {
            relayRetryAt = nil
        }
        if !sampleMode, cacheGeneration != PhoneCacheAccess.generation(in: defaults) {
            rebuild(now: now)
        }
        if !force, !isDue(readingKeys: includeKeys, now: now) { return }
        let relayMode: RelayReadMode = !includeRelay ? .none : (forPush ? .push : .full)
        if let running {
            let next = queuePass(after: running, readsKeys: includeKeys, relayMode: relayMode, manual: manual, now: fixedNow)
            _ = await TimeLimit.run(Self.passWait, otherwise: ()) { await next.value }
            return
        }
        await startPass(includeKeys: includeKeys, relayMode: relayMode, manual: manual, now: now, fixedNow: fixedNow)
    }

    private func startPass(includeKeys: Bool, relayMode: RelayReadMode, manual: Bool, now: Date, fixedNow: Date?,
                           deadline: ContinuousClock.Instant? = nil) async {
        let previousKeyRefresh = lastKeyRefresh
        if deadline == nil { lastRefresh = now }
        if deadline == nil, includeKeys {
            lastKeyRefresh = now
        }
        let pass = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshPass(readsKeys: includeKeys, relayMode: relayMode, manual: manual, now: now, deadline: deadline, clock: { fixedNow ?? .now })
        }
        running = pass
        isRefreshing = true
        await withTaskCancellationHandler {
            await pass.value
        } onCancel: {
            pass.cancel()
        }
        if deadline == nil, pass.isCancelled, includeKeys, lastKeyRefresh == now {
            lastKeyRefresh = previousKeyRefresh
        }
        if running == pass {
            running = nil
            isRefreshing = false
        }
    }

    private func queuePass(after running: Task<Void, Never>, readsKeys: Bool, relayMode: RelayReadMode = .full, manual: Bool = false, now: Date?) -> Task<Void, Never> {
        queuedReadsKeys = queuedReadsKeys || readsKeys
        queuedRelayMode = RelayReadMode(rawValue: max(queuedRelayMode.rawValue, relayMode.rawValue)) ?? .full
        queuedManual = queuedManual || manual
        if let now {
            queuedNow = now
        }
        if let queued {
            return queued
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            await running.value
            guard let self, !Task.isCancelled else { return }
            if self.running == running {
                self.running = nil
                self.isRefreshing = false
            }
            let readsKeys = self.queuedReadsKeys
            let relayMode = self.queuedRelayMode
            let manual = self.queuedManual
            let now = self.queuedNow
            self.queued = nil
            self.queuedReadsKeys = false
            self.queuedRelayMode = .none
            self.queuedManual = false
            self.queuedNow = nil
            await self.refresh(force: true, includeKeys: readsKeys, includeRelay: relayMode != .none, forPush: relayMode == .push, manual: manual, now: now)
        }
        queued = task
        return task
    }

    func keepCurrent(
        interval: TimeInterval = MobileStore.liveInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) async {
        var liveSkippedTicks = 0
        while !Task.isCancelled {
            do {
                try await sleep(interval)
            } catch {
                return
            }
            let allOtherSourcesLive = !relaySources.isEmpty && relaySources.allSatisfy {
                $0.kind == CollectorKind.mac.rawValue && $0.envelope?.live?.answers == true
            }
            if liveState == .live, allOtherSourcesLive, liveSkippedTicks < 2 {
                liveSkippedTicks += 1
                await refresh(includeRelay: false)
            } else {
                liveSkippedTicks = 0
                await refresh()
            }
        }
    }

    private func isDue(readingKeys: Bool, now: Date) -> Bool {
        guard let last = readingKeys ? lastKeyRefresh : lastRefresh else { return true }
        return !(0..<Self.foregroundInterval).contains(now.timeIntervalSince(last))
    }

    private func refreshPass(readsKeys: Bool, relayMode: RelayReadMode = .full, manual: Bool = false, now: Date, deadline: ContinuousClock.Instant?, clock: @escaping @Sendable () -> Date) async {
        history.takePending(now: now)
        async let relayRead: Void = relayMode != .none ? readRelayAndPresent(forPush: relayMode == .push, now: now, clock: clock) : ()
        let budget = deadline == nil ? credentialDiscoveryBudget : min(3, credentialDiscoveryBudget)
        async let keyRead: Void = readsKeys ? readKeys(now: now, budget: budget, clock: clock) : ()
        async let sessionRead: Void = readsKeys ? readSessions(now: now, manual: manual, budget: budget, deadline: deadline, clock: clock) : ()
        _ = await (relayRead, keyRead, sessionRead)
        guard !Task.isCancelled else { return }

        followTimeZone()
        rebuild(now: clock())
        if deadline != nil {
            history.saveIfNeeded()
            await sendAlerts(now: clock(), shortcut: true)
            return
        }
        await liveActivityUpdate?.value
        guard !Task.isCancelled else { return }
        await publish(now: now)
        await sendAlerts(now: now)
        history.saveIfNeeded()
        guard readsKeys else { return }
        await pruneEvents(now: now)
        if relayPhase == .ready, !subscriptionsCurrent {
            await prepareNotifications()
        }
    }

    private func readRelayAndPresent(forPush: Bool = false, now: Date, clock: @escaping @Sendable () -> Date) async {
        await readRelay(forPush: forPush, now: now, clock: clock)
        guard !Task.isCancelled, relay != nil || relayReads != nil else { return }
        rebuild(now: clock())
    }

    private func readRelay(forPush: Bool = false, now: Date, clock: @escaping @Sendable () -> Date) async {
        guard let reads = relayAccess else {
            relayPhase = .unavailable
            return
        }
        if isWaitingForRelay(now) { return }
        let generation = relayGeneration
        if relaySources.isEmpty {
            relayPhase = .loading
        }
        let names = RelaySourceRefresh.names(in: relaySnapshot)
        do {
            let account = try await Self.iCloud { try await reads.accountStatus() }
            guard relayGeneration == generation, !Task.isCancelled else { return }
            switch account {
            case .available:
                cacheGeneration = PhoneCacheAccess.markAvailable(in: defaults, expecting: cacheGeneration)
            case .noAccount:
                SyncHealthLog.record(.cloudRead, .noAccount, in: defaults)
                resetRelayAccount(phase: .noAccount)
                return
            default:
                SyncHealthLog.record(.cloudRead, .unavailable, in: defaults)
                relayPhase = .failed(RelayErrorPolicy.unusableAccount(account) ?? "Couldn't reach iCloud.")
                return
            }
            let readStartedAt = Date()
            let budget = iCloudBudget
            let hedgeDelay = min(RelayReadings.hedgeDelay, budget)
            let readContents = forPush ? (reads.pushContents ?? reads.contents) : reads.contents
            let hedge: Task<CloudRelay.SourceRead?, Never>? = if let readSources = reads.sources, !names.isEmpty {
                Task {
                    do { try await Task.sleep(for: .seconds(hedgeDelay)) }
                    catch { return nil }
                    guard !Task.isCancelled else { return nil }
                    return try? await Self.iCloud { try await readSources(names) }
                }
            } else {
                nil
            }
            let contents: CloudRelay.Contents
            do {
                contents = try await Self.iCloud(budget: budget) { try await readContents() }
                hedge?.cancel()
            } catch {
                guard relayGeneration == generation, !Task.isCancelled else {
                    hedge?.cancel()
                    return
                }
                SyncHealthLog.record(.cloudRead, error is ICloudTimeout ? .timedOut : .failed, in: defaults)
                logger.error("relay read failed: \(String(describing: error), privacy: .public)")
                if Self.allowsSourcesByName(after: error), let read = reads.sources, !names.isEmpty {
                    let fallback: CloudRelay.SourceRead?
                    if error is ICloudTimeout, let hedge {
                        if let hedged = await hedge.value {
                            fallback = hedged
                        } else {
                            fallback = try? await Self.iCloud({ try await read(names) })
                        }
                    } else {
                        hedge?.cancel()
                        fallback = try? await Self.iCloud({ try await read(names) })
                    }
                    if let fallback, relayGeneration == generation, !Task.isCancelled, adoptSourcesByName(fallback, now: clock()) {
                        SyncHealthLog.record(.cloudRead, fallback.isComplete ? .ok : .failed, in: defaults)
                        scheduleRelayRecovery()
                        return
                    }
                } else {
                    hedge?.cancel()
                }
                handleRelayError(error, now: clock())
                scheduleRelayRecovery()
                return
            }
            guard relayGeneration == generation, !Task.isCancelled else { return }
            let sources = keepingNewer(contents.sources, now: clock())
            ownRecord = sources.first { $0.id == sourceID }?.envelope
            relaySources = sources.filter { $0.id != sourceID }
            if forPush {
                let presentIDs = Set(sources.map(\.id))
                relayHistories = relayHistories.filter { presentIDs.contains($0.key) }
                for (id, history) in contents.histories {
                    relayHistories[id] = history
                }
            } else {
                relayHistories = contents.histories
            }
            relayRetryAt = nil
            relayConnectionFailed = false
            let readAt = clock()
            cloudReadAt = readAt
            relaySnapshot = ReadingCache.RelaySnapshot(checkedAt: readAt, sources: sources.compactMap { source in
                source.envelope.map { ReadingCache.SourceSnapshot(RelayMerge.Source(
                    id: source.id, label: source.label, envelope: $0, kind: CollectorKind(recordKind: source.kind)
                )) }
            })
            relayReadOnce = true
            guard !contents.deletedByUser else {
                handleRelayError(CKError(.userDeletedZone), now: clock())
                return
            }
            relayPhase = .ready
            SyncHealthLog.record(.cloudRead, .ok, in: defaults)
            adoptPreferences(contents.alertPreferences, readStartedAt: readStartedAt)
        } catch {
            guard relayGeneration == generation, !Task.isCancelled else { return }
            SyncHealthLog.record(.cloudRead, error is ICloudTimeout ? .timedOut : .failed, in: defaults)
            logger.error("relay read failed: \(String(describing: error), privacy: .public)")
            handleRelayError(error, now: clock())
            scheduleRelayRecovery()
        }
    }

    private var relayAccess: MobileRelayReads? {
        let known = RelaySourceRefresh.names(in: relaySnapshot) + [sourceID]
        return relayReads ?? relay.map { relay in
            MobileRelayReads(accountStatus: { try await relay.accountStatus() },
                             contents: { try await relay.contents(known: known) },
                             sources: { try await relay.sources(named: $0) },
                             liveSources: { try await relay.sources(named: $0, conditional: true) },
                             pushContents: { try await relay.contents(known: known, includeHistory: false, includePreferences: true) },
                             requestLive: { try await relay.requestLive(viewer: $0, requestedAt: $1, until: $2) },
                             releaseLive: { try await relay.releaseLive(viewer: $0, requestedAt: $1) })
        }
    }

    enum LiveState: Equatable {
        case off
        case unsupported
        case asking
        case live
        case unanswered
        case unreachable
    }

    static let answerWait: TimeInterval = 45
    static let askingPoll: TimeInterval = 3
    static let livePoll: TimeInterval = 5
    static let quietPoll: TimeInterval = 10
    static let macSilence: TimeInterval = 90
    static let localPoll: TimeInterval = 0.5

    var liveLabel: String? {
        guard liveState == .live, let requestedAt = liveRequestedAt else { return nil }
        let labels = relaySources.filter { source in
            guard let envelope = source.envelope, envelope.live?.answering(sourceID, requestedAt: requestedAt, at: .now) == true else { return false }
            return Date.now.timeIntervalSince(envelope.checkedAt) < Self.macSilence
        }.map(\.label)
        return labels.isEmpty ? nil : Array(Set(labels)).sorted().joined(separator: " and ")
    }

    func refreshNote(for reading: Reading, now: Date) -> String? {
        guard liveState == .live, !sampleMode, reading.origin == .mac,
              let request = liveRequestedAt, let id = reading.sourceID,
              let envelope = relaySources.first(where: { $0.id == id })?.envelope,
              !ReadingFreshness.isFuture(envelope.checkedAt, now: now),
              now.timeIntervalSince(envelope.checkedAt) < Self.macSilence else { return nil }
        return envelope.live?.note(for: reading.provider, viewer: sourceID, request: request, now: now)
    }

    func askLive(now: Date = .now) {
        guard liveRequestedAt != nil else { return }
        liveRequestedAt = now
        liveSessionStart = now
        if liveState != .unsupported { liveState = .asking }
    }

    func watchLive(
        clock: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) async {
        guard allowsExternalEffects, !sampleMode, let reads = relayAccess, let read = reads.liveSources ?? reads.sources,
              let request = reads.requestLive, liveRequestedAt == nil else { return }
        let viewer = sourceID
        let started = clock()
        liveRequestedAt = started
        liveSessionStart = started
        var renewed: (requestedAt: Date, at: Date)?
        defer {
            liveState = .off
            liveRequestedAt = nil
            if let asked = renewed?.requestedAt, let release = reads.releaseLive, !isWaitingForRelay(.now) {
                Task { _ = try? await Self.iCloud { try await release(viewer, asked) } }
            }
        }
        while !Task.isCancelled {
            let now = clock()
            let requestedAt = liveRequestedAt ?? started
            guard now.timeIntervalSince(liveSessionStart ?? started) < LiveDemand.session else {
                liveState = .off
                do { try await sleep(Self.livePoll) } catch { return }
                continue
            }
            let macs = liveMacs
            guard !macs.isEmpty else {
                liveState = .off
                do { try await sleep(Self.localPoll) } catch { return }
                continue
            }
            guard macs.contains(where: { $0.live?.answers == true }) else {
                liveState = .unsupported
                do { try await sleep(Self.livePoll) } catch { return }
                continue
            }
            var failed = false
            if isWaitingForRelay(now) {
                liveState = .unreachable
                do { try await sleep(Self.askingPoll) } catch { return }
                continue
            }
            if renewed?.requestedAt != requestedAt || renewed.map({ !(0..<LiveDemand.renewal).contains(now.timeIntervalSince($0.at)) }) == true {
                let generation = relayGeneration
                do {
                    try await Self.iCloud { try await request(viewer, requestedAt, now.addingTimeInterval(LiveDemand.lifetime)) }
                    if relayGeneration == generation { renewed = (requestedAt, now) }
                } catch {
                    guard relayGeneration == generation, !Task.isCancelled else { return }
                    noteLiveFailure(error, now: clock())
                    failed = true
                }
                guard !Task.isCancelled else { return }
                if isWaitingForRelay(clock()) { continue }
            }
            let readGeneration = relayGeneration
            let ids = macs.map { $0.id }
            do {
                let result = try await Self.iCloud { try await read(ids) }
                if relayGeneration == readGeneration, !Task.isCancelled { adoptLive(result, now: clock()) }
            } catch {
                guard relayGeneration == readGeneration, !Task.isCancelled else { return }
                noteLiveFailure(error, now: clock())
                failed = true
            }
            guard !Task.isCancelled else { return }
            let current = liveRequestedAt ?? requestedAt
            let answered = relaySources.contains { source in
                guard let envelope = source.envelope, envelope.live?.answering(viewer, requestedAt: current, at: clock()) == true else { return false }
                return clock().timeIntervalSince(envelope.checkedAt) < Self.macSilence
            }
            if answered {
                liveState = .live
            } else if failed {
                liveState = .unreachable
            } else {
                liveState = clock().timeIntervalSince(current) >= Self.answerWait ? .unanswered : .asking
            }
            let settling = clock().timeIntervalSince(current) < Self.answerWait
            let pause = settling ? Self.askingPoll : answered ? Self.livePoll : Self.quietPoll
            do { try await sleep(pause) } catch { return }
        }
    }

    private var liveMacs: [(id: String, live: RelayLive?)] {
        let read = relaySources.filter { CollectorKind(recordKind: $0.kind) == .mac }.map { ($0.id, $0.envelope?.live) }
        guard read.isEmpty else { return read }
        return (relaySnapshot?.sources ?? []).filter { ($0.kind ?? .mac) == .mac }.map { ($0.id, $0.envelope.live) }
    }

    private func adoptLive(_ read: CloudRelay.SourceRead, now: Date) {
        let before = relaySources.map(\.envelope)
        guard adoptSourcesByName(read, now: now, confirmsCloudRead: false) else { return }
        if relaySources.map(\.envelope) != before { rebuild(now: now) }
    }

    private func keepingNewer(_ sources: [CloudRelay.Source], now: Date) -> [CloudRelay.Source] {
        let shown = Dictionary(relaySources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return sources.map { source in
            guard let kept = shown[source.id], let keptEnvelope = kept.envelope, let envelope = source.envelope,
                  !RelaySourceRefresh.newer(envelope, than: keptEnvelope, now: now) else { return source }
            return kept
        }
    }

    private func noteLiveFailure(_ error: any Error, now: Date) {
        guard let error = error as? CKError,
              error.retryAfterSeconds != nil || [.requestRateLimited, .zoneBusy, .serviceUnavailable].contains(error.code) else { return }
        let until = now.addingTimeInterval(min(3600, error.retryAfterSeconds ?? RelayPublishPolicy.minimumInterval))
        liveRetryAt = max(liveRetryAt ?? until, until)
    }

    private static func allowsSourcesByName(after error: any Error) -> Bool {
        if error is ICloudTimeout || error is RelayDirectRead.Incomplete { return true }
        guard let error = error as? CKError else { return false }
        return error.retryAfterSeconds == nil
            && ![.notAuthenticated, .requestRateLimited, .zoneBusy, .serviceUnavailable].contains(error.code)
    }

    private func adoptSourcesByName(_ read: CloudRelay.SourceRead, now: Date, confirmsCloudRead: Bool = true) -> Bool {
        guard let snapshot = relaySnapshot, !read.isEmpty else { return false }
        let contents = RelaySourceRefresh.contents(from: snapshot, histories: relayHistories, read: read, now: now)
        if let own = contents.sources.first(where: { $0.id == sourceID }) {
            ownRecord = own.envelope
        } else if read.missing.contains(sourceID) {
            ownRecord = nil
        }
        relaySources = contents.sources.filter { $0.id != sourceID }
        relayHistories = contents.histories
        relaySnapshot = ReadingCache.RelaySnapshot(checkedAt: snapshot.checkedAt, sources: contents.sources.compactMap { source in
            source.envelope.map { ReadingCache.SourceSnapshot(RelayMerge.Source(
                id: source.id, label: source.label, envelope: $0, kind: CollectorKind(recordKind: source.kind)
            )) }
        }, removed: RelaySourceRefresh.removals(of: snapshot, after: read, now: now))
        if read.isComplete, confirmsCloudRead { cloudReadAt = now }
        if confirmsCloudRead { relayRetryAt = nil }
        relayConnectionFailed = false
        relayReadOnce = true
        if case .failed = relayPhase { relayPhase = .ready }
        if relayPhase == .loading { relayPhase = .ready }
        return true
    }

    func accountChanged() {
        running?.cancel()
        queued?.cancel()
        queued = nil
        queuedReadsKeys = false
        queuedRelayMode = .none
        queuedManual = false
        queuedNow = nil
        lastKeyRefresh = nil
        resetRelayAccount(phase: relay == nil ? .unavailable : .idle)
        rebuild()
    }

    private func resetRelayAccount(phase: RelayPhase, invalidateCache: Bool = true) {
        let previous = cacheURL.flatMap(ReadingCache.load).flatMap {
            !$0.isSample && $0.accountGeneration == cacheGeneration ? credentials?.filtered($0, sourceID: sourceID) : nil
        }
        let retainedLocal = previous?.localSource?.envelope.providers
            ?? previous?.items.filter { $0.source == Self.localLabel }.map(\.provider) ?? []
        if invalidateCache {
            if phase == .noAccount { PhoneCacheAccess.markSignedOut(in: defaults) }
            else { PhoneCacheAccess.invalidate(in: defaults) }
        }
        cacheGeneration = PhoneCacheAccess.generation(in: defaults)
        relayGeneration = UUID()
        relaySources = []
        relayHistories = [:]
        ownRecord = nil
        if previous != nil { retainedDeviceReadings = retainedLocal }
        relayReadOnce = true
        relayRetryAt = nil
        liveRetryAt = nil
        relayConnectionFailed = false
        cloudReadAt = nil
        relaySnapshot = nil
        relayRecovery?.cancel()
        relayRecovery = nil
        preferencesBase = nil
        preferencesSharedAt = nil
        sharingPreferences?.cancel()
        sharingPreferences = nil
        shareAgain = false
        preparingNotifications?.cancel()
        preparingNotifications = nil
        subscriptionsCurrent = false
        publishPolicy.reset()
        lastHistoryHour = nil
        lastHistoryHash = nil
        cachedAccountFingerprint = nil
        unclaimed = []
        defaults.set(false, forKey: Keys.published)
        defaults.set(false, forKey: Keys.alertPreferencesShared)
        defaults.set(false, forKey: Keys.alertsFiltered)
        defaults.removeObject(forKey: Keys.prunedAt)
        relayPhase = phase
    }

    var watchReadings: ReadingCache? {
        guard !sampleMode, let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults), !cache.isSample else { return nil }
        return cache.applyingLocalBudgetReferences(in: defaults)
    }

    private var preferencesBase: AlertPreferences? {
        get { defaults.data(forKey: Keys.alertPreferencesBase).flatMap { try? RelayEnvelope.decoder.decode(AlertPreferences.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? RelayEnvelope.encoder.encode($0) }, forKey: Keys.alertPreferencesBase) }
    }

    private func adoptPreferences(_ remote: AlertPreferences?, readStartedAt: Date) {
        guard sharingPreferences == nil else { return }
        if let preferencesSharedAt, readStartedAt < preferencesSharedAt { return }
        let resolution = AlertPreferencesSync.resolve(base: preferencesBase, local: alertPreferences, remote: remote)
        if resolution.needsPublish {
            defaults.set(false, forKey: Keys.alertPreferencesShared)
        } else if let remote, resolution.preferences.sameChoices(as: remote) {
            preferencesBase = remote
            defaults.set(true, forKey: Keys.alertPreferencesShared)
        }
        take(resolution.preferences)
    }

    private func take(_ preferences: AlertPreferences) {
        guard preferences != alertPreferences else { return }
        let subscriptionsChange = preferences.subscribedKeys != alertPreferences.subscribedKeys
        adoptingPreferences = true
        alertPreferences = preferences
        adoptingPreferences = false
        if subscriptionsChange {
            Task { await prepareNotifications() }
        }
    }

    private func followTimeZone() {
        let zone = TimeZone.current.identifier
        guard !sampleMode, defaults.string(forKey: Keys.followedTimeZone) != zone else { return }
        defaults.set(zone, forKey: Keys.followedTimeZone)
        guard alertPreferences.timeZoneID != zone else { return }
        followingTimeZone = true
        alertPreferences.timeZoneID = zone
        followingTimeZone = false
    }

    private var preferencesHere: AlertPreferences {
        var preferences = alertPreferences
        preferences.timeZoneID = TimeZone.current.identifier
        return preferences
    }

    static let iCloudBudget: TimeInterval = 20
    @ObservationIgnored var iCloudBudget: TimeInterval = MobileStore.iCloudBudget

    private struct ICloudTimeout: Error {}

    private static func iCloud<T: Sendable>(budget: TimeInterval = iCloudBudget, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let result = await TimeLimit.run(budget, otherwise: Result<T, any Error>.failure(ICloudTimeout())) {
            do {
                return .success(try await work())
            } catch {
                return .failure(error)
            }
        }
        if case .failure(let error) = result, error is ICloudTimeout, Task.isCancelled {
            throw CancellationError()
        }
        return try result.get()
    }

    private func isWaitingForRelay(_ now: Date) -> Bool {
        let waits = [relayRetryAt, liveRetryAt].compactMap { $0 }.filter { $0 > now && $0.timeIntervalSince(now) <= 3600 }
        return !waits.isEmpty
    }

    private func handleRelayError(_ error: Error, now: Date = .now) {
        relayConnectionFailed = error is ICloudTimeout || RelayErrorPolicy.isConnectionFailure(error)
        let outcome: RelayErrorPolicy.Outcome = error is ICloudTimeout
            ? .retry(after: Self.connectionRetry, message: "Couldn't reach iCloud. Trying again soon.")
            : RelayErrorPolicy.outcome(for: error, defaultRetry: RelayPublishPolicy.minimumInterval, networkRetry: Self.connectionRetry)
        switch outcome {
        case .noAccount:
            resetRelayAccount(phase: .noAccount)
        case .paused(let message):
            lastHistoryHour = nil
            lastHistoryHash = nil
            defaults.removeObject(forKey: Keys.publishedHistoryHashes)
            relayPhase = .failed(message)
        case .failed(let message):
            relayPhase = .failed(message)
        case .retry(let after, let message):
            relayRetryAt = now.addingTimeInterval(after)
            relayPhase = .failed(message)
        case .unavailable:
            relayPhase = .unavailable
        case .cancelled:
            break
        }
    }

    private func scheduleRelayRecovery() {
        guard relayConnectionFailed, relayRecovery == nil, !platformEffects.applicationIsBackground() else { return }
        relayRecovery = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(Self.connectionRetry)) } catch { return }
            guard let self else { return }
            defer { self.relayRecovery = nil }
            guard !Task.isCancelled, self.relayConnectionFailed, !self.platformEffects.applicationIsBackground() else { return }
            await self.refresh(force: true, includeKeys: false)
        }
    }

    private func readKeys(now: Date, budget: TimeInterval, clock: @escaping @Sendable () -> Date) async {
        let keys = self.keys
        guard let lookups = await keyDiscovery.read(within: budget, operation: {
            await BlockingIO.run {
                Provider.allCases.filter(\.readsWithKey).reduce(into: [Provider: APIKeyStore.Lookup]()) { lookups, provider in
                    lookups[provider] = keys.lookup(for: provider)
                }
            }
        }), !Task.isCancelled else { return }
        guard let revision = credentials else { return }
        let unreadable = Set(lookups.filter { $0.value == .unreadable }.keys)
        let providers = Provider.allCases.filter { provider in
            if case .found = lookups[provider] { return true }
            return unreadable.contains(provider) && keyedProviders.contains(provider)
        }
        keyedProviders = providers
        keysRead = true
        defaults.set(providers.map(\.rawValue), forKey: Keys.keyedProviders)
        for provider in localStatuses.keys where provider.readsWithKey && !providers.contains(provider) {
            localStatuses[provider] = nil
            localCheckedAt[provider] = nil
            localFailedAt[provider] = nil
        }
        let gate = keyGate
        var claims: [Provider: KeyFetchGate.FetchClaim] = [:]
        for provider in providers where !unreadable.contains(provider) && !revision.pending.contains(provider.rawValue) {
            if let until = rateLimitedUntil[provider], until > now, until.timeIntervalSince(now) <= ProviderStatus.longestRetry { continue }
            claims[provider] = gate.claim(provider, at: now)
        }
        await withTaskGroup(of: (Provider, Result<QuotaSnapshot, ProviderError>).self) { group in
            for (provider, claim) in claims {
                if localStatuses[provider] == nil {
                    localStatuses[provider] = .loading
                }
                group.addTask {
                    await (provider, APIKeyClient(provider: provider, keys: keys).fetchWithinBudget(onWorkFinished: { result in gate.complete(claim, result: result) }))
                }
            }
            for await (provider, result) in group {
                guard accepts(provider.rawValue, from: revision) else { continue }
                if Task.isCancelled, case .failure = result {
                    if let claim = claims[provider] { gate.restoreAttempt(claim) }
                    if localStatuses[provider] == .loading {
                        localStatuses[provider] = nil
                    }
                    continue
                }
                apply(provider, result: result, now: clock())
            }
        }
    }

    private func readSessions(now: Date, manual: Bool, budget: TimeInterval, deadline: ContinuousClock.Instant?,
                              clock: @escaping @Sendable () -> Date) async {
        guard let sessions, let refresher else { return }
        let owners = Array(Set(PhoneSignIn.providers.map(PhoneSignIn.sessionOwner)))
        guard let lookups = await sessionDiscovery.read(within: budget, operation: {
            await BlockingIO.run {
                owners.reduce(into: [Provider: PhoneSessionStore.Lookup]()) { lookups, owner in
                    lookups[owner] = sessions.lookup(for: owner)
                }
            }
        }), !Task.isCancelled else { return }
        guard let revision = credentials else { return }
        let unreadable = Set(lookups.filter { $0.value == .unreadable }.keys)
        let signedIn = PhoneSignIn.providers.filter { provider in
            let owner = PhoneSignIn.sessionOwner(for: provider)
            guard PhoneConnect.productionAllowlist.contains(provider) else { return false }
            if case .found = lookups[owner] { return true }
            return unreadable.contains(owner) && sessionProviders.contains(provider)
        }
        let skipped = notOnPlan.filter { signedIn.contains($0.key) }
        let gate = keyGate
        let heldOff = { [rateLimitedUntil] (provider: Provider) -> Bool in
            if let until = rateLimitedUntil[provider], until > now, until.timeIntervalSince(now) <= ProviderStatus.longestRetry { return true }
            if let last = gate.lastAttempt(provider), (0..<PhoneSignIn.minimumInterval).contains(now.timeIntervalSince(last)) { return true }
            return gate.isResting(provider, now: now)
        }
        let wasPaused = Set((defaults.array(forKey: MacCoveragePause.defaultsKey) as? [String] ?? []).compactMap(Provider.init(rawValue:)))
        let coverage = coverage
        let decided = Set(signedIn.filter { provider in
            MacCoveragePause.remembered(macAge: PhoneConnect.macReadingAge(provider, sources: coverage, now: now),
                                        wasPaused: wasPaused.contains(provider))
        })
        let paused = manual ? [] : decided
        if decided != wasPaused {
            logger.notice("session reads paused for a Mac: \(decided.count, privacy: .public)")
        }
        pausedSessions = paused
        defaults.set(decided.isEmpty ? nil : decided.map(\.rawValue).sorted(), forKey: MacCoveragePause.defaultsKey)
        let plan = PhoneSignIn.plansToRead(signedIn: signedIn, notOnPlan: skipped, now: now, paused: paused, isHeldOff: heldOff)
        let recheck = plan.rechecks
        let providers = plan.listed.filter { !recheck.contains($0) }
        setSessionProviders(providers)
        for provider in localStatuses.keys where PhoneSignIn.method(for: provider) != nil && !providers.contains(provider) {
            localStatuses[provider] = nil
            localCheckedAt[provider] = nil
            localFailedAt[provider] = nil
        }
        refusedSessions = Set(lookups.compactMap { owner, lookup -> Provider? in
            if case .found(let metadata) = lookup, metadata.state == .rejected { return owner }
            return nil
        })
        let clientRefused = Set(lookups.compactMap { owner, lookup -> Provider? in
            if case .found(let metadata) = lookup, metadata.state == .rejected, metadata.clientRefused == true { return owner }
            return nil
        })
        let refused = Set(providers.filter { refusedSessions.contains(PhoneSignIn.sessionOwner(for: $0)) })
        for provider in refused {
            let owner = PhoneSignIn.sessionOwner(for: provider)
            let message = clientRefused.contains(owner) ? PhoneSessionClient.clientRefused : PhoneSessionClient.needsSignIn
            apply(provider, result: .failure(.signedOut(message)), now: now)
        }
        var claims: [Provider: KeyFetchGate.FetchClaim] = [:]
        for provider in plan.due {
            let owner = PhoneSignIn.sessionOwner(for: provider)
            guard !refusedSessions.contains(owner), !unreadable.contains(owner), !revision.pending.contains(provider.rawValue) else { continue }
            claims[provider] = gate.claim(provider, at: now)
        }
        guard !claims.isEmpty else { return }
        let endBackgroundWork = platformEffects.beginBackgroundWork("Plan readings")
        defer { endBackgroundWork() }
        let sessionSend = sessionSend
        await withTaskGroup(of: (Provider, PhoneSessionReader.Check).self) { group in
            for (provider, claim) in claims {
                if localStatuses[provider] == nil, !recheck.contains(provider) {
                    localStatuses[provider] = .loading
                }
                let client = PhoneSessionClient(provider: provider, store: sessions, send: sessionSend(provider))
                let reader = PhoneSessionReader(client: client, refresher: refresher)
                group.addTask {
                    let check = await TimeLimit.run(2 * TokenroomHTTP.fetchBudget, otherwise: PhoneSessionReader.Check.result(.failure(.unreachable))) {
                        let outcome = await reader.check(now: now, deadline: deadline)
                        switch outcome {
                        case .result(let result): gate.complete(claim, result: result, at: clock())
                        case .deferred:
                            gate.restoreAttempt(claim)
                            claim.finish()
                        }
                        return outcome
                    }
                    return (provider, check)
                }
            }
            for await (provider, check) in group {
                guard accepts(provider.rawValue, from: revision) else { continue }
                guard case .result(let result) = check else {
                    if localStatuses[provider] == .loading { localStatuses[provider] = nil }
                    continue
                }
                if Task.isCancelled, case .failure = result {
                    if let claim = claims[provider] { gate.restoreAttempt(claim) }
                    if localStatuses[provider] == .loading { localStatuses[provider] = nil }
                    continue
                }
                if PhoneSignIn.sessionOwner(for: provider) != provider, case .failure(.notEntitled) = result {
                    notOnPlan[provider] = now
                    clearLocalReading(provider)
                    setSessionProviders(sessionProviders.filter { $0 != provider })
                    continue
                }
                if recheck.contains(provider) {
                    guard case .success = result else { continue }
                    notOnPlan[provider] = nil
                    setSessionProviders(PhoneSignIn.providers.filter { $0 == provider || sessionProviders.contains($0) })
                }
                apply(provider, result: result, now: clock())
            }
        }
    }

    private var notOnPlan: [Provider: Date] {
        get {
            let saved = defaults.dictionary(forKey: Keys.sessionNotOnPlan) as? [String: Date] ?? [:]
            return Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in Provider(rawValue: key).map { ($0, value) } })
        }
        set {
            defaults.set(newValue.isEmpty ? nil : Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }), forKey: Keys.sessionNotOnPlan)
        }
    }

    private func setSessionProviders(_ providers: [Provider]) {
        sessionProviders = providers
        defaults.set(providers.map(\.rawValue), forKey: Keys.sessionProviders)
    }

    private func apply(_ provider: Provider, result: Result<QuotaSnapshot, ProviderError>, now: Date) {
        switch result {
        case .success(let raw):
            localStatuses[provider] = .live(raw)
            localCheckedAt[provider] = raw.fetchedAt
            localFailedAt[provider] = nil
            rateLimitedUntil[provider] = nil
            history.record(raw.applyingBudget(reference: budgetReference(for: provider)), now: now)
            history.saveIfNeeded()
            rebuild(now: now)
        case .failure(let error):
            let next = ProviderStatus.failure(error, cached: localStatuses[provider]?.snapshot, lastChecked: localCheckedAt[provider], now: now)
            if let until = ProviderStatus.retryDate(after: error, now: now) {
                rateLimitedUntil[provider] = until
            }
            localStatuses[provider] = next
            localFailedAt[provider] = now
        }
    }

    private func budgeted(_ status: ProviderStatus, for provider: Provider) -> ProviderStatus {
        let reference = budgetReference(for: provider)
        switch status {
        case .live(let snapshot):
            return .live(snapshot.applyingBudget(reference: reference))
        case .stale(let snapshot):
            return .stale(snapshot.applyingBudget(reference: reference))
        case .expired(let message, let cached):
            return .expired(message, cached: cached?.applyingBudget(reference: reference))
        case .rateLimited(let until, let cached):
            return .rateLimited(until: until, cached: cached?.applyingBudget(reference: reference))
        case .unreachable(let cached):
            return .unreachable(cached: cached?.applyingBudget(reference: reference))
        case .loading, .signedOut, .notEntitled:
            return status
        }
    }

    private func showCachedReadings() {
        if sampleMode {
            rebuild()
            return
        }
        guard let cacheURL, let saved = PhoneCacheAccess.load(at: cacheURL, defaults: defaults), !saved.isSample else { return }
        let cache = saved.applyingLocalBudgetReferences(in: defaults)
        storedReadings = cache.items.map { Reading($0) }
        coverage = cache.carriedSources(excluding: Self.localLabel).map(\.source).covering
        lastSavedCache = saved
        cloudReadAt = saved.cloudReadAt
        lastHandoverRunOuts = saved.runOuts
        lastHandoverChecks = WatchHandoffSchedule.checks(in: saved)
    }

    func ageReadings(at date: Date) { presentationNow = date }

    @discardableResult
    private func reconcileCachedRelay(now: Date) -> Bool {
        guard let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults), !cache.isSample,
              let snapshot = cache.relaySnapshot
        else { return false }
        guard !relayReadOnce || (relaySnapshot?.checkedAt ?? cloudReadAt).map({
            ReadingFreshness.ownOrdering(snapshot.checkedAt, now: now).timeIntervalSince1970
                > ReadingFreshness.ownOrdering($0, now: now).timeIntervalSince1970
        }) ?? true else {
            return adoptNewerCopies(from: snapshot, cloudReadAt: cache.cloudReadAt, now: now)
        }
        relaySnapshot = snapshot
        cloudReadAt = [cloudReadAt, cache.cloudReadAt ?? snapshot.checkedAt].compactMap(\.self)
            .max { ReadingFreshness.ownOrdering($0, now: now) < ReadingFreshness.ownOrdering($1, now: now) }
        relayReadOnce = true
        ownRecord = snapshot.sources.first { $0.id == sourceID }?.envelope
        relaySources = snapshot.sources.filter { $0.id != sourceID }.map { source in
            CloudRelay.Source(id: source.id, kind: source.kind == .mac ? "mac" : "iphone", label: source.label,
                              modifiedAt: source.envelope.checkedAt, envelope: source.envelope, needsNewerApp: false)
        }
        let sourceIDs = Set(snapshot.sources.map(\.id))
        relayHistories = relayHistories.filter { sourceIDs.contains($0.key) }
        for item in cache.items {
            guard let sourceID = item.sourceID, sourceIDs.contains(sourceID) else { continue }
            for (window, history) in item.history {
                relayHistories[sourceID, default: RelayHistory(series: [:])].series[RelayHistory.key(provider: item.id, window: window)] = history
            }
        }
        return true
    }

    private func adoptNewerCopies(from snapshot: ReadingCache.RelaySnapshot, cloudReadAt cached: Date?, now: Date) -> Bool {
        let order = { (date: Date) in ReadingFreshness.ordering(date, now: now) }
        var changed = false
        for copy in snapshot.sources where copy.envelope.isReadable {
            if copy.id == sourceID {
                if let own = ownRecord, order(copy.envelope.checkedAt) > order(own.checkedAt) {
                    ownRecord = copy.envelope
                    changed = true
                }
                continue
            }
            guard let index = relaySources.firstIndex(where: { $0.id == copy.id }),
                  let kept = relaySources[index].envelope, order(copy.envelope.checkedAt) > order(kept.checkedAt)
            else { continue }
            relaySources[index].envelope = copy.envelope
            changed = true
        }
        let membershipAt = relaySnapshot?.checkedAt ?? snapshot.checkedAt
        var removed = relaySnapshot?.removals(after: membershipAt, now: now) ?? [:]
        for (id, date) in snapshot.removals(after: membershipAt, now: now) where id != sourceID {
            guard removed[id].map({ order(date) > order($0) }) ?? true else { continue }
            removed[id] = date
            if relaySources.contains(where: { $0.id == id }) {
                relaySources.removeAll { $0.id == id }
                relayHistories[id] = nil
                changed = true
            }
        }
        guard changed else { return false }
        if var current = relaySnapshot {
            current.sources = current.sources.compactMap { known in
                guard removed[known.id] == nil else { return nil }
                return snapshot.sources.first { $0.id == known.id && order($0.envelope.checkedAt) > order(known.envelope.checkedAt) } ?? known
            }
            current.removed = removed.isEmpty ? nil : removed
            relaySnapshot = current
        }
        if let cached, cloudReadAt.map({ ReadingFreshness.ownOrdering(cached, now: now) > ReadingFreshness.ownOrdering($0, now: now) }) ?? true {
            cloudReadAt = cached
        }
        return true
    }

    private func rebuild(now: Date = .now) {
        presentationNow = now
        if sampleMode {
            var cache = SampleData.cache(now: now)
            cache.credentialRevisions = credentials?.revisions.isEmpty == false ? credentials?.revisions : nil
            storedReadings = cache.items.map { Reading($0, now: now) }
            disconnected = []
            coverage = []
            saveCache(cache)
            return
        }

        if cacheGeneration != PhoneCacheAccess.generation(in: defaults) {
            running?.cancel()
            queued?.cancel()
            queued = nil
            queuedReadsKeys = false
            queuedRelayMode = .none
            queuedManual = false
            queuedNow = nil
            lastKeyRefresh = nil
            resetRelayAccount(phase: relay == nil ? .unavailable : .idle, invalidateCache: false)
        }
        reconcileCachedRelay(now: now)

        var sources = relaySources.compactMap { source in
            source.envelope.map { RelayMerge.Source(id: source.id, label: source.label, envelope: $0, kind: CollectorKind(recordKind: source.kind)) }
        }
        var histories = relayHistories
        if !relayReadOnce, let previous = PhoneCacheAccess.load(at: cacheURL, defaults: defaults) {
            for carried in previous.carriedSources(excluding: Self.localLabel) {
                sources.append(carried.source)
                histories[carried.source.id] = carried.history
            }
        }
        coverage = sources.covering
        let own = localEnvelope(now: now)
        if !own.providers.isEmpty || !sources.isEmpty || xUsageChoice != .inherited {
            sources.append(RelayMerge.Source(id: sourceID, label: Self.localLabel, envelope: own, kind: .thisPhone))
            histories[sourceID] = RelayHistory(series: history.weeks)
        }
        let output = ReadingAssembler.assemble(sources: sources, histories: histories, now: now)
        var cache = ReadingCache(savedAt: now, isSample: false, items: output.connected)
        cache.cloudReadAt = cloudReadAt
        cache.relaySnapshot = relaySnapshot
        cache.localSource = ReadingCache.SourceSnapshot(RelayMerge.Source(
            id: sourceID, label: Self.localLabel, envelope: own, kind: .thisPhone
        ))
        guard let credentials else { return }
        cache.credentialRevisions = credentials.revisions.isEmpty ? nil : credentials.revisions
        cache = credentials.filtered(cache, sourceID: sourceID)
        guard let shown = saveCache(cache)?.items else { return }
        storedReadings = shown.map { Reading($0, now: now) }
        disconnected = output.disconnected.map { Reading($0, now: now) }
        guard allowsExternalEffects else { return }
        let providers = shown.map(\.provider)
        let preferences = preferencesHere
        let samples = LiveActivities.readingSamples(shown)
        let previous = liveActivityUpdate
        let effects = platformEffects
        liveActivityUpdate = Task {
            await previous?.value
            await effects.updateLiveActivities(providers, preferences, samples, now)
        }
    }

    private func recentSamples(for providers: [RelayProvider]) -> [String: [String: [(date: Date, used: Double)]]] {
        var samples: [String: [String: [(date: Date, used: Double)]]] = [:]
        for provider in providers {
            guard let key = Provider(rawValue: provider.id) else { continue }
            for window in provider.windows where window.isMetered {
                let recent = history.samples(provider: key, window: window.id)
                if !recent.isEmpty {
                    samples[provider.id, default: [:]][window.id] = recent
                }
            }
        }
        return samples
    }

    @discardableResult
    private func saveCache(_ cache: ReadingCache) -> ReadingCache? {
        guard allowsExternalEffects, let cacheURL else { return cache }
        var cache = cache
        cache.accountGeneration = cacheGeneration
        let endWork = platformEffects.beginBackgroundWork("readings")
        defer { endWork() }
        do {
            guard let committed = try PhoneCacheAccess.commit(cache, at: cacheURL, defaults: defaults,
                                                              generation: cacheGeneration, now: max(.now, cache.savedAt)) else { return nil }
            cache = committed
        } catch is CacheFileLock.Busy {
            logger.notice("cache busy; showing what is saved merged with this pass")
            guard cacheGeneration == PhoneCacheAccess.generation(in: defaults) else { return nil }
            return PhoneCacheAccess.load(at: cacheURL, defaults: defaults)?.mergingUpdate(cache, now: max(.now, cache.savedAt)) ?? cache
        } catch {
            logger.error("cache save failed: \(String(describing: error), privacy: .public)")
            return cacheGeneration == PhoneCacheAccess.generation(in: defaults) ? cache : nil
        }
        let previous = lastSavedCache
        lastSavedCache = cache
        retainedDeviceReadings = []
        let changed = cache.materialHash(at: cache.savedAt) != previous?.materialHash(at: cache.savedAt)
        let runOuts = cache.runOuts
        let checks = WatchHandoffSchedule.checks(in: cache)
        let handover = changed || RelayPublishPolicy.runOutsMoved(runOuts, since: lastHandoverRunOuts)
                || WatchHandoffSchedule.checksMoved(checks, since: lastHandoverChecks)
        if handover, !cache.isSample {
            if let saved = PhoneCacheAccess.load(at: cacheURL, defaults: defaults) {
                platformEffects.sendToWatch(saved.applyingLocalBudgetReferences(in: defaults))
            }
            lastHandoverRunOuts = runOuts
            lastHandoverChecks = checks
        }
        if changed { changesGivenOut += 1 }
        reloadWidgets(for: cache, at: cache.savedAt)
        return cache
    }

    private func reloadWidgets(for cache: ReadingCache, at now: Date, background: Bool? = nil) {
        guard allowsExternalEffects else { return }
        guard WidgetReloadSchedule.needsReload(cache, since: WidgetReloadSchedule.load(from: defaults), at: now,
            background: background ?? platformEffects.applicationIsBackground(),
            reloads: WidgetReloadLog.count(lastDayBefore: now, defaults: defaults)) else { return }
        platformEffects.reloadWidgets()
        WidgetReloadSchedule.record(cache, at: now, in: defaults)
    }

    func becameActive(now: Date = .now) {
        guard allowsExternalEffects else { return }
        if relayConnectionFailed {
            relayRetryAt = nil
            lastRefresh = nil
            lastKeyRefresh = nil
        }
        guard prepareCredentials() else { return }
        let cached = PhoneCacheAccess.load(at: cacheURL, defaults: defaults)
        if reconcileCachedRelay(now: now) || cached?.localSource != lastSavedCache?.localSource {
            rebuild(now: now)
        }
        if let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults) {
            reloadWidgets(for: cache, at: now, background: false)
        }
    }

    func reading(id: String) -> Reading? {
        readings.reading(for: id, provider: \.provider) ?? disconnected.first { $0.id == id }
    }

    var lastChecked: Date? {
        readings.compactMap { $0.provider.checkedAt ?? $0.provider.fetchedAt }.min()
    }

    var oldestLiveChecked: Date? {
        readings.filter(\.provider.isLive).compactMap { $0.provider.checkedAt ?? $0.provider.fetchedAt }.min()
    }

    var sourceSummary: String? {
        UsageBoard.sourceSummary(readings.map(\.source))
    }

    func connectAction(for provider: Provider, now: Date = .now) -> PhoneConnect.Action {
        PhoneConnect.action(for: provider, sources: coverage, now: now)
    }

    func connectList(now: Date = .now) -> [(provider: Provider, action: PhoneConnect.Action)] {
        PhoneConnect.connectList(sources: coverage, now: now)
    }

    var needsNewerApp: Bool {
        relaySources.contains(where: \.needsNewerApp)
    }

    private static let standInLimit = RelayMerge.maxSourceAge

    private func localEnvelope(now: Date) -> RelayEnvelope {
        let saved = savedOwnReadings(now: now)
        let knowsKeys = keysRead || defaults.array(forKey: Keys.keyedProviders) != nil
        let owned = Provider.allCases.filter { provider in
            guard credentials?.pending.contains(provider.rawValue) == false else { return false }
            if !provider.readsWithKey { return sessionProviders.contains(provider) }
            if knowsKeys { return keyedProviders.contains(provider) }
            return saved.readings[provider.rawValue] != nil || saved.statuses[provider.rawValue] != nil
        }
        let providers = owned.map { provider -> RelayProvider in
            let standIn = saved.readings[provider.rawValue]?.applyingBudget(reference: budgetReference(for: provider))
            guard let status = localStatuses[provider], status != .loading else {
                return standIn ?? saved.statuses[provider.rawValue] ?? RelayProvider(provider: provider, status: .loading, checkedAt: nil)
            }
            let budgetedStatus = budgeted(status, for: provider)
            var mine = RelayProvider(provider: provider, status: budgetedStatus, checkedAt: localCheckedAt[provider])
            let at = max(now, localCheckedAt[provider] ?? now)
            for index in mine.windows.indices where mine.windows[index].isMetered {
                let window = mine.timedQuota(mine.windows[index])
                if let pace = Pace.evaluate(
                    used: window.used,
                    kind: window.windowKind,
                    resetsAt: window.resetsAt,
                    startsAt: window.startsAt,
                    windowSeconds: window.periodSec,
                    samples: history.samples(provider: provider, window: window.id),
                    isStale: budgetedStatus.isStale,
                    now: at
                ) {
                    mine.windows[index].pace = RelayPace(runsOutAt: pace.runsOutAt)
                }
            }
            guard var standIn, !["signedOut", "expired", "notEntitled"].contains(mine.state),
                  let standInTime = Self.readingTime(standIn),
                  Self.readingTime(mine).map({ ReadingFreshness.ownOrdering(standInTime, now: now) > $0 }) ?? true
            else { return mine }
            if !mine.isLive, let failedAt = localFailedAt[provider], failedAt > standInTime {
                standIn.state = mine.state
                standIn.message = mine.message
            }
            return standIn
        }
        return RelayEnvelope(producer: "iphone", appVersion: TokenroomIdentity.version, checkedAt: now, providers: providers,
                             sharedXSource: xUsageChoice.relayValue)
    }

    private func savedOwnReadings(now: Date) -> (readings: [String: RelayProvider], statuses: [String: RelayProvider]) {
        let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults)
        let cached = cache.map {
            $0.isSample ? [] : ($0.localSource?.envelope.providers
                ?? $0.items.filter { $0.source == Self.localLabel }.map(\.provider))
        } ?? []
        var newest: [String: RelayProvider] = [:]
        let echoes = ownRecord?.providers.filter { credentials?.permitsEcho($0.id) == true } ?? []
        for provider in echoes + cached + retainedDeviceReadings {
            guard let time = Self.readingTime(provider), now.timeIntervalSince(time) < Self.standInLimit else { continue }
            if let kept = newest[provider.id], let keptTime = Self.readingTime(kept),
               ReadingFreshness.ownOrdering(keptTime, now: now) >= ReadingFreshness.ownOrdering(time, now: now) { continue }
            newest[provider.id] = provider
        }
        var filteredOwn = ownRecord
        filteredOwn?.providers = echoes
        let envelopes = [filteredOwn, cache?.isSample == false ? cache?.localSource?.envelope : nil]
            .compactMap { $0 }
            .filter { (0..<Self.standInLimit).contains(now.timeIntervalSince($0.checkedAt)) }
            .sorted { $0.checkedAt > $1.checkedAt }
        var statuses: [String: RelayProvider] = [:]
        for envelope in envelopes {
            for provider in envelope.providers where Self.readingTime(provider) == nil && !provider.isAwaitingFirstReading
                && newest[provider.id] == nil && statuses[provider.id] == nil {
                statuses[provider.id] = provider
            }
        }
        return (newest, statuses)
    }

    private static func readingTime(_ provider: RelayProvider) -> Date? {
        provider.checkedAt ?? provider.fetchedAt
    }

    private func publish(now: Date) async {
        let generation = relayGeneration
        let revision = credentials
        guard let relay, relayPhase == .ready, !sampleMode, keysRead, credentials?.pending.isEmpty == true else { return }
        let published = defaults.bool(forKey: Keys.published)
        guard !localProviders.isEmpty || published || xUsageChoice != .inherited else { return }
        var sending = localEnvelope(now: now)
        sending.providers.removeAll(where: \.isAwaitingFirstReading)
        let envelope = sending
        if let relayRetryAt, relayRetryAt > now { return }
        if let liveRetryAt, liveRetryAt > now { return }
        if publishPolicy.isDue(envelope, now: now) {
            do {
                let sourceID = sourceID
                try await Self.iCloud { try await relay.publish(sourceID: sourceID, kind: "iphone", label: "iPhone", envelope: envelope) }
                guard generation == relayGeneration, revision == credentials, !Task.isCancelled else { return }
                publishPolicy.didSend(envelope, at: now)
                defaults.set(true, forKey: Keys.published)
                SyncHealthLog.record(.cloudWrite, .ok, in: defaults)
            } catch {
                guard generation == relayGeneration, revision == credentials, !Task.isCancelled else { return }
                SyncHealthLog.record(.cloudWrite, error is ICloudTimeout ? .timedOut : .failed, in: defaults)
                logger.error("relay publish failed: \(String(describing: error), privacy: .public)")
                handleRelayError(error, now: now)
                return
            }
        }
        guard generation == relayGeneration, revision == credentials, !Task.isCancelled else { return }
        let hour = UsageHistory.hourStart(now)
        let relayHistory = history.relayHistory(for: localProviders)
        guard lastHistoryHour != hour, !relayHistory.series.isEmpty else { return }
        let digest = relayHistory.contentDigest()
        if let digest, lastHistoryHash == digest {
            lastHistoryHour = hour
            return
        }
        var savedHashes = defaults.dictionary(forKey: Keys.publishedHistoryHashes) as? [String: String] ?? [:]
        var fingerprint = cachedAccountFingerprint
        if let digest, !savedHashes.isEmpty {
            if fingerprint == nil, let fetched = try? await Self.iCloud({ try await relay.accountFingerprint() }),
               generation == relayGeneration, !Task.isCancelled {
                cachedAccountFingerprint = fetched
                fingerprint = fetched
            }
            if let fingerprint, savedHashes[fingerprint] == digest {
                lastHistoryHash = digest
                lastHistoryHour = hour
                return
            }
        }
        guard generation == relayGeneration, revision == credentials, !Task.isCancelled else { return }
        do {
            let sourceID = sourceID
            try await Self.iCloud { try await relay.publishHistory(sourceID: sourceID, history: relayHistory) }
            guard generation == relayGeneration, revision == credentials, !Task.isCancelled else { return }
            lastHistoryHour = hour
            lastHistoryHash = digest
            if let digest {
                if fingerprint == nil, let fetched = try? await Self.iCloud({ try await relay.accountFingerprint() }),
                   generation == relayGeneration, !Task.isCancelled {
                    cachedAccountFingerprint = fetched
                    fingerprint = fetched
                }
                if let fingerprint {
                    savedHashes[fingerprint] = digest
                    defaults.set(savedHashes, forKey: Keys.publishedHistoryHashes)
                }
            }
        } catch {
            logger.error("relay history failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func sendAlerts(now: Date, shortcut: Bool = false) async {
        guard !sampleMode, !localStatuses.isEmpty, credentials?.pending.isEmpty == true, !Task.isCancelled else { return }
        if !shortcut { await claimShownAlerts(now: now) }
        guard credentials?.pending.isEmpty == true, !Task.isCancelled else { return }
        let windowKey = { (provider: String, window: String) in
            provider + "/" + CopilotBilling.currentWindowID(provider: provider, window: window)
        }
        var sharedMacResets: [Date] = []
        var coveredWindows = Set<String>()
        var coveredProviders = Set<String>()
        for envelope in coverage.filter({ $0.kind == .mac }).map(\.envelope) where envelope.producer == "mac" && now.timeIntervalSince(envelope.checkedAt) < 3600 {
            for raw in envelope.usageProviders {
                guard let provider = ReadingFreshness.present(raw, fallback: envelope.checkedAt, now: now), provider.isLive else { continue }
                coveredProviders.insert(provider.id)
                for window in provider.windows where window.isMetered {
                    coveredWindows.insert(windowKey(provider.id, window.id))
                    if provider.sharedXWeekly(window) == true, let reset = window.resetsAt { sharedMacResets.append(reset) }
                }
            }
        }
        let isCovered = { (alert: UsageAlert) -> Bool in
            if alert.sharedXWeekly == true, let reset = alert.resetsAt,
               sharedMacResets.contains(where: { AlertRules.isSameInstance($0, reset) }) { return true }
            guard let window = alert.window else { return coveredProviders.contains(alert.provider) }
            return coveredWindows.contains(windowKey(alert.provider, window))
        }
        let preferences = preferencesHere
        let read = localProviders.compactMap { provider in
            localStatuses[provider].map { RelayProvider(provider: provider, status: budgeted($0, for: provider), checkedAt: localCheckedAt[provider]) }
        }
        let visible = readings.map(\.provider)
        let grouped = Set(visible.flatMap { $0.sharedXConnections ?? [] })
        let usage = XSubscription.presenting(read, using: xUsageChoice.source, provider: \.self).compactMap { local -> RelayProvider? in
            guard grouped.contains(local.id) else { return local }
            guard let shown = visible.first(where: { $0.id == local.id }) else { return nil }
            return shown.primaryWindowID == "on-demand" ? local.grokExtraReading : local
        }
        alertLedger.discardCoveredAlerts(in: visible)
        alertLedger.process(usage, preferences: preferences, samples: recentSamples(for: usage), now: now)
        let due = alertLedger.due(preferences: preferences, now: now).filter { !isCovered($0) }
        alertLedger.save(to: directory)
        _ = await deliverAlerts(due, now: now)
    }

    func deliverAlerts(_ due: [UsageAlert], now: Date) async -> [String] {
        guard allowsExternalEffects, let revision = credentials else { return [] }
        let generation = relayGeneration
        var accepted: [String] = []
        for alert in due {
            guard generation == relayGeneration else { return accepted }
            guard !Task.isCancelled else { return accepted }
            guard accepts(alert.provider, from: revision), alertLedger.sent[alert.id] == nil else { continue }
            let claimed = await claim(alert, now: now)
            guard accepts(alert.provider, from: revision) else { continue }
            guard !Task.isCancelled || generation != relayGeneration else { return accepted }
            let delivered: Bool
            let needsClaim: Bool
            switch claimed {
            case .ours:
                delivered = await notify(alert)
                needsClaim = generation != relayGeneration
            case .taken:
                delivered = true
                needsClaim = false
            case .unasked:
                delivered = await notify(alert)
                needsClaim = true
            }
            if delivered, accepts(alert.provider, from: revision) {
                if needsClaim {
                    var shown = unclaimed
                    if !shown.contains(where: { $0.alert.id == alert.id }) {
                        shown.append(ShownAlert(alert: alert, shownAt: now, revision: revision.revisions[alert.provider]))
                        unclaimed = shown
                    }
                }
                accepted.append(alert.id)
                alertLedger.markSent([alert.id], at: now)
                alertLedger.save(to: directory)
            }
        }
        return accepted
    }

    enum Claim: Sendable {
        case ours
        case taken
        case unasked
    }

    private func claim(_ alert: UsageAlert, now: Date) async -> Claim {
        let revision = credentials
        if let claimOverride { return await claimOverride(alert, now) }
        guard let relay, relayPhase == .ready, defaults.bool(forKey: Keys.alertsFiltered) else { return .unasked }
        do {
            if try await Self.iCloud({ try await relay.wentOutOnANeighbouringDay(alert, now: now) }) {
                return .taken
            }
            guard !Task.isCancelled, revision == credentials else { return .unasked }
            switch try await Self.iCloud({ try await relay.claimAlert(alert) }) {
            case .created, .shownElsewhere:
                return .ours
            case .pushed:
                return .taken
            }
        } catch {
            logger.error("alert claim failed: \(String(describing: error), privacy: .public)")
            return .unasked
        }
    }

    private struct ShownAlert: Codable {
        var alert: UsageAlert
        var shownAt: Date
        var revision: UUID?
    }

    private var unclaimed: [ShownAlert] {
        get { defaults.data(forKey: Keys.unclaimedAlerts).flatMap { try? JSONDecoder().decode([ShownAlert].self, from: $0) } ?? [] }
        set { defaults.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: Keys.unclaimedAlerts) }
    }

    private func claimShownAlerts(now: Date) async {
        let generation = relayGeneration
        guard let revision = credentials else { return }
        let shown = unclaimed.filter { now.timeIntervalSince($0.shownAt) < AlertLedger.pendingLifetime &&
            $0.revision == revision.revisions[$0.alert.provider] }
        guard let relay, relayPhase == .ready, defaults.bool(forKey: Keys.alertsFiltered), !shown.isEmpty else {
            unclaimed = shown
            return
        }
        var left: [ShownAlert] = []
        for item in shown {
            guard generation == relayGeneration, revision == credentials, !Task.isCancelled else { return }
            do {
                let alert = item.alert
                _ = try await Self.iCloud { try await relay.claimAlert(alert) }
            } catch {
                left.append(item)
            }
        }
        guard generation == relayGeneration, !Task.isCancelled else { return }
        guard revision == credentials else { return }
        unclaimed = left
    }

    private func notify(_ alert: UsageAlert) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.threadIdentifier = alert.provider
        content.interruptionLevel = .active
        do {
            try await notificationScheduler(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
            return true
        } catch {
            logger.error("notification not scheduled: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    func shareAlertPreferences() async {
        if let sharingPreferences {
            shareAgain = true
            await sharingPreferences.value
            return
        }
        let generation = relayGeneration
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                guard self.relayGeneration == generation, !Task.isCancelled else { return }
                self.shareAgain = false
                await self.sharePreferencesOnce()
            } while self.shareAgain && !Task.isCancelled
            if self.relayGeneration == generation { self.sharingPreferences = nil }
        }
        sharingPreferences = task
        await task.value
    }

    private func sharePreferencesOnce() async {
        let generation = relayGeneration
        guard let relay, relayPhase == .ready, !defaults.bool(forKey: Keys.alertPreferencesShared) else { return }
        let local = alertPreferences
        do {
            let base = preferencesBase
            let resolution = try await Self.iCloud { try await relay.syncAlertPreferences(base: base, local: local) }
            guard relayGeneration == generation, !Task.isCancelled else { return }
            if resolution.needsPublish {
                preferencesSharedAt = Date()
            }
            preferencesBase = resolution.preferences
            if alertPreferences.sameChoices(as: local) {
                defaults.set(true, forKey: Keys.alertPreferencesShared)
                take(resolution.preferences)
            } else {
                take(AlertPreferences.merged(base: local, local: alertPreferences, remote: resolution.preferences))
                shareAgain = true
            }
        } catch {
            logger.error("alert preferences not shared: \(String(describing: error), privacy: .public)")
        }
    }

    private func pruneEvents(now: Date) async {
        await shareAlertPreferences()
        let generation = relayGeneration
        guard let relay, relayPhase == .ready else { return }
        if let pruned = defaults.object(forKey: Keys.prunedAt) as? Date, now.timeIntervalSince(pruned) < 86_400 { return }
        do {
            try await Self.iCloud { try await relay.pruneEvents(now: now) }
            guard generation == relayGeneration, !Task.isCancelled else { return }
            defaults.set(now, forKey: Keys.prunedAt)
        } catch {
            logger.error("alert pruning failed: \(String(describing: error), privacy: .public)")
        }
    }

    func deleteICloudData() async throws {
        guard let relay else { return }
        try await relay.deleteAllData()
        relaySources = []
        relayHistories = [:]
        relayReadOnce = true
        let now = Date.now
        cloudReadAt = now
        relaySnapshot = .init(checkedAt: now, sources: [])
        publishPolicy.reset()
        lastHistoryHour = nil
        lastHistoryHash = nil
        cachedAccountFingerprint = nil
        defaults.removeObject(forKey: Keys.publishedHistoryHashes)
        ownRecord = nil
        subscriptionsCurrent = false
        preferencesBase = nil
        defaults.set(false, forKey: Keys.published)
        defaults.set(false, forKey: Keys.alertPreferencesShared)
        rebuild()
        await prepareNotifications()
    }

    func backgroundRefresh() async {
        await scheduleBackgroundRefresh()
        await refresh(force: true)
        SyncHealthLog.record(.backgroundRefresh, Task.isCancelled ? .timedOut : .ok, in: defaults)
    }

    func refreshForPush(now fixedNow: Date? = nil) async -> Bool {
        let before = changesGivenOut
        let clock: () -> Date = { fixedNow ?? .now }
        if liveRequestedAt != nil, !isWaitingForRelay(clock()), let read = relayAccess?.sources {
            let ids = liveMacs.map { $0.id }
            if !ids.isEmpty {
                let generation = relayGeneration
                do {
                    let result = try await Self.iCloud { try await read(ids) }
                    if relayGeneration == generation { adoptLive(result, now: clock()) }
                } catch {
                    if relayGeneration == generation { noteLiveFailure(error, now: clock()) }
                }
                return changesGivenOut != before
            }
        }
        await refresh(force: true, includeKeys: false, forPush: true, now: fixedNow)
        return changesGivenOut != before
    }

    func scheduleBackgroundRefresh(now: Date = .now) async {
        guard allowsExternalEffects else { return }
        do {
            try await platformEffects.scheduleBackgroundRefresh(now)
        } catch {
            logger.error("background refresh not scheduled: \(String(describing: error), privacy: .public)")
        }
    }

    @ObservationIgnored private var preparingNotifications: Task<Void, Never>?

    func prepareNotifications() async {
        guard allowsExternalEffects else { return }
        if let preparingNotifications { await preparingNotifications.value; return }
        guard let relay else { return }
        let generation = relayGeneration
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.relayGeneration == generation { self.preparingNotifications = nil } }
            repeat {
                guard self.relayGeneration == generation, !Task.isCancelled else { return }
                let keys = self.alertPreferences.subscribedKeys
                do {
                    let filtered = try await Self.iCloud { try await relay.ensureSubscriptions(alertKeys: keys) }
                    guard self.relayGeneration == generation, !Task.isCancelled else { return }
                    guard keys == self.alertPreferences.subscribedKeys else { continue }
                    self.defaults.set(filtered, forKey: Keys.alertsFiltered)
                    self.subscriptionsCurrent = true
                    return
                } catch {
                    guard self.relayGeneration == generation, !Task.isCancelled else { return }
                    self.subscriptionsCurrent = false
                    self.logger.error("subscriptions failed: \(String(describing: error), privacy: .public)")
                    return
                }
            } while !Task.isCancelled
        }
        preparingNotifications = task
        await task.value
    }

    private func accepts(_ id: String, from started: PhoneCredentials) -> Bool {
        guard let credentials, !credentials.pending.contains(id), !started.pending.contains(id) else { return false }
        return credentials.revisions[id] == started.revisions[id]
    }

    private func prepareCredentials() -> Bool {
        if changingCredentials { return credentials != nil }
        do {
            let previous = try PhoneCredentials.load(at: cacheURL)
            if let credentials, credentials == previous, previous.pending.isEmpty { return true }
            if credentials == nil { alertLedger = AlertLedger.load(from: directory) }
            let current = previous.pending.isEmpty ? previous : try PhoneCredentials.recover(at: cacheURL)
            var changed = Set(previous.pending.compactMap(Provider.init(rawValue:)))
            if let credentials {
                changed.formUnion(Provider.allCases.filter { credentials.revisions[$0.id] != current.revisions[$0.id] })
            }
            adoptCredentials(current, resetting: changed)
            return true
        } catch {
            return false
        }
    }

    private func clearLocalReading(_ provider: Provider) {
        localStatuses[provider] = nil
        localCheckedAt[provider] = nil
        localFailedAt[provider] = nil
    }

    private func adoptCredentials(_ current: PhoneCredentials, resetting providers: Set<Provider>) {
        credentials = current
        history.use(current.revisions)
        alertLedger.useCredentialRevisions(current.revisions)
        if !current.revisions.isEmpty {
            alertLedger.save(to: directory)
            unclaimed = unclaimed.filter { $0.revision == current.revisions[$0.alert.provider] }
            _ = try? PhoneCacheAccess.withCurrentCredentials(current, at: cacheURL) { history.pruneRetiredCaches() }
        }
        guard !providers.isEmpty else { return }
        keyDiscovery.invalidate()
        sessionDiscovery.invalidate()
        retainedDeviceReadings.removeAll { item in providers.contains { $0.id == item.id } }
        for provider in providers {
            clearLocalReading(provider)
            keyGate.reset(provider)
            rateLimitedUntil[provider] = nil
        }
        notOnPlan = notOnPlan.filter { !providers.contains($0.key) }
        refusedSessions.subtract(providers)
        pausedSessions.subtract(providers)
        lastKeyRefresh = nil
        lastHistoryHour = nil
        lastHistoryHash = nil
        publishPolicy.reset()
    }

    private func writeRevision(_ write: () throws -> PhoneCredentials) async throws -> PhoneCredentials {
        for _ in 0..<2 {
            do { return try write() }
            catch is CacheFileLock.Busy { try? await Task.sleep(for: .milliseconds(50)) }
        }
        return try write()
    }

    private func changeCredentials(_ providers: Set<Provider>, now: Date?, write: () async throws -> Void) async throws {
        guard !changingCredentials, prepareCredentials(), let previous = credentials else { throw CacheFileLock.Busy() }
        changingCredentials = true
        defer { changingCredentials = false }
        let pending = try await writeRevision { try previous.begin(providers, at: cacheURL) }
        credentials = pending
        keyDiscovery.invalidate()
        sessionDiscovery.invalidate()
        storedReadings.removeAll { $0.origin == .thisPhone && pending.pending.contains($0.id) }
        disconnected.removeAll { $0.origin == .thisPhone && pending.pending.contains($0.id) }
        do {
            try await write()
        } catch {
            if let restored = try? await writeRevision({ try pending.finish(providers, at: cacheURL, restoring: previous) }) {
                credentials = restored
                rebuild(now: now ?? .now)
            }
            throw error
        }
        let current = try await writeRevision { try pending.finish(providers, at: cacheURL) }
        adoptCredentials(current, resetting: providers)
    }

    func metadata(for provider: Provider) async -> APIKeyStore.Metadata? {
        let keys = self.keys
        return await BlockingIO.run { keys.metadata(for: provider) }
    }

    func saveKey(_ key: String, for provider: Provider, region: String?, warning: String? = nil, now: Date? = nil) async throws {
        let keys = self.keys
        try await changeCredentials([provider], now: now) {
            try await BlockingIO.run { try keys.save(key, for: provider, region: region, warning: warning, now: now ?? .now) }
        }
        keyedProviders = Provider.allCases.filter { $0 == provider || keyedProviders.contains($0) }
        defaults.set(keyedProviders.map(\.rawValue), forKey: Keys.keyedProviders)
        hasOnboarded = true
        if sampleMode {
            sampleMode = false
        }
        await refresh(force: true, now: now)
    }

    func removeKey(for provider: Provider, now: Date? = nil) async throws {
        let keys = self.keys
        try await changeCredentials([provider], now: now) {
            try await BlockingIO.run { try keys.remove(for: provider) }
        }
        keyedProviders.removeAll { $0 == provider }
        defaults.set(keyedProviders.map(\.rawValue), forKey: Keys.keyedProviders)
        rebuild(now: now ?? .now)
        await refresh(force: true, now: now)
    }

    func sessionMetadata(for provider: Provider) async -> PhoneSessionMetadata? {
        guard let sessions else { return nil }
        let owner = PhoneSignIn.sessionOwner(for: provider)
        return await BlockingIO.run { sessions.metadata(for: owner) }
    }

    func saveSession(_ session: PhoneSession, for provider: Provider, now: Date? = nil) async throws {
        guard let refresher, PhoneConnect.productionAllowlist.contains(provider) else { throw PhoneSessionStore.SessionError.encoding }
        let owner = PhoneSignIn.sessionOwner(for: provider)
        let covered = Set(PhoneSignIn.sharingSession(with: provider))
        try await changeCredentials(covered, now: now) {
            try await refresher.replace(owner, with: session, now: now ?? .now)
        }
        setSessionProviders(PhoneSignIn.providers.filter { covered.contains($0) || sessionProviders.contains($0) })
        rebuild(now: now ?? .now)
        hasOnboarded = true
        if sampleMode {
            sampleMode = false
        }
        Task { await refresh(force: true, now: now) }
    }

    func removeSession(for provider: Provider, now: Date? = nil) async throws {
        guard let refresher else { return }
        let owner = PhoneSignIn.sessionOwner(for: provider)
        let covered = Set(PhoneSignIn.sharingSession(with: provider))
        try await changeCredentials(covered, now: now) {
            try await refresher.replace(owner, with: nil)
        }
        setSessionProviders(sessionProviders.filter { !covered.contains($0) })
        rebuild(now: now ?? .now)
        await refresh(force: true, now: now)
    }

    func budgetUnit(for provider: Provider, region: String? = nil) -> String {
        let shown = (readings + disconnected).first { $0.id == provider.rawValue }?.provider
        return BudgetReferencePreferences.editorUnit(for: provider, region: region,
            readingUnit: localStatuses[provider]?.snapshot?.budgetUnit
                ?? shown?.windows.first { $0.amount != nil }?.amount?.unit)
    }

    func budgetCurrency(for provider: Provider, region: String? = nil) -> String {
        budgetUnit(for: provider, region: region).uppercased()
    }

    func budget(for provider: Provider) -> Double? {
        BudgetReferencePreferences.amount(in: defaults, for: provider)
    }

    func budgetReference(for provider: Provider) -> BudgetReference? {
        BudgetReferencePreferences.reference(in: defaults, for: provider)
    }

    func setBudget(_ value: Double?, for provider: Provider, unit: String? = nil) {
        var budgets = (defaults.dictionary(forKey: Keys.budgets) as? [String: Double]) ?? [:]
        if let value, (!value.isFinite || value <= 0) { return }
        let unit = unit ?? budgetUnit(for: provider)
        let reference = value.map { BudgetReference(amount: $0, unit: unit) }
        if let reference, !reference.isValid { return }
        var references = defaults.dictionary(forKey: Keys.budgetReferences) ?? [:]
        references[provider.rawValue] = reference?.propertyList
        budgets[provider.rawValue] = value
        defaults.set(budgets, forKey: Keys.budgets)
        defaults.set(references, forKey: Keys.budgetReferences)
        rebuild()
        Task { await publish(now: .now) }
    }

    var relayStatusText: String {
        switch relayPhase {
        case .idle, .loading: "Checking…"
        case .ready: "Connected"
        case .unavailable: relayIsInThisBuild ? "Can't access iCloud" : "Not available in this build"
        case .noAccount: "Sign in to iCloud in Settings"
        case .failed(let message): message
        }
    }
}

extension MobileStore {
    enum ShortcutOutcome: Sendable, Equatable {
        case updated, unchanged, unavailable, busy, timedOut
    }

    func refreshFromShortcut(now fixedNow: Date? = nil, budget: TimeInterval = 20) async -> ShortcutOutcome {
        guard allowsExternalEffects, !sampleMode else { return .unavailable }
        guard running == nil else { return .busy }
        let deadline = ContinuousClock.now.advanced(by: .seconds(budget))
        let outcome = await TimeLimit.run(budget, otherwise: ShortcutOutcome.timedOut) {
            await self.checkPhoneUsage(now: fixedNow, deadline: deadline)
        }
        if outcome == .timedOut, let refresher {
            await TimeLimit.run(3, otherwise: ()) { await refresher.drain() }
        }
        return outcome
    }

    private func checkPhoneUsage(now fixedNow: Date?, deadline: ContinuousClock.Instant) async -> ShortcutOutcome {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return .timedOut }
        guard !sampleMode, !changingCredentials, prepareCredentials(), let credentials, let cacheURL else { return .unavailable }
        guard running == nil else { return .busy }
        let now = fixedNow ?? .now
        if cacheGeneration != PhoneCacheAccess.generation(in: defaults) { rebuild(now: now) }
        let before = localCheckedAt
        let previous = PhoneCacheAccess.load(at: cacheURL, defaults: defaults)?.localSource?.envelope.providers ?? []
        await startPass(includeKeys: true, relayMode: .none, manual: false, now: now, fixedNow: fixedNow, deadline: deadline)
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return .timedOut }
        guard let saved = PhoneCacheAccess.load(at: cacheURL, defaults: defaults) else { return .unavailable }
        for item in saved.localSource?.envelope.providers ?? [] {
            guard item.isLive, let provider = Provider(rawValue: item.id), accepts(item.id, from: credentials),
                  case .live = localStatuses[provider], let checked = localCheckedAt[provider],
                  checked > (before[provider] ?? .distantPast), let stamp = item.checkedAt,
                  abs(stamp.timeIntervalSince(checked)) < 1 else { continue }
            let old = previous.first { $0.id == item.id }
            if stamp > (old?.checkedAt ?? old?.fetchedAt ?? .distantPast) { return .updated }
        }
        return localProviders.isEmpty ? .unavailable : .unchanged
    }
}
