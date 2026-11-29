import CloudKit
import Foundation
import Observation
import UserNotifications
import os

/// Read-side boundary, so recovery and partial presentation can be exercised without iCloud.
struct MobileRelayReads: Sendable {
    var accountStatus: @Sendable () async throws -> CKAccountStatus
    var contents: @Sendable () async throws -> CloudRelay.Contents
    var sources: (@Sendable ([String]) async throws -> CloudRelay.SourceRead)? = nil
    var requestLive: (@Sendable (String, Date, Date) async throws -> Void)? = nil
    var releaseLive: (@Sendable (String, Date) async throws -> Void)? = nil
}

/// A blocked Security call keeps one physical discovery in flight. Callers can time out while
/// later refreshes join it; credential changes fence its eventual result without stacking work.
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

/// Everything the iPhone shows: readings your Macs relay through iCloud, providers read with keys
/// added on this iPhone or plans signed in to on it, or sample data. Saves the merged readings for
/// widgets and, while this iPhone reads any itself, relays its own readings to your other devices.
/// Readings only: keys and sessions never leave this iPhone's Keychain.
@Observable
@MainActor
final class MobileStore {
    enum RelayPhase: Equatable {
        case idle
        case loading
        case ready
        /// This build has no iCloud container (an unsigned build).
        case unavailable
        case noAccount
        case failed(String)
    }

    /// One provider to show, and where its reading came from.
    struct Reading: Identifiable, Equatable {
        var provider: RelayProvider
        var source: String
        /// A week of hourly usage per window ID, when the source sent it.
        var history: [String: UsageHistory]
        var pace: Pace?
        /// Which device the reading came from: this iPhone, another iPhone, or a Mac.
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
        static let alertPreferences = "alertPreferences"
        static let alertPreferencesShared = "alertPreferencesShared"
        static let alertPreferencesBase = "alertPreferencesBase"
        static let prunedAt = "eventsPrunedAt"
        static let alertsFiltered = "alertSubscriptionFiltered"
        static let unclaimedAlerts = "unclaimedAlerts"
        static let keyedProviders = "keyedProviders"
        /// Read by the widgets too, so they keep this iPhone's plan readings.
        static let sessionProviders = "sessionProviders"
        static let sessionNotOnPlan = "sessionNotOnPlan"
        static let followedTimeZone = "followedTimeZone"
    }

    static let localLabel = "This iPhone"
    /// Coming back to the app refreshes once this much time has passed.
    static let foregroundInterval: TimeInterval = 60
    /// How long a refresh asked for during another waits for the pass that follows it.
    static let passWait: TimeInterval = 120
    static let backgroundTaskID = "app.tokenroom.refresh"
    /// How often to ask iOS for a background refresh. iOS decides when it actually runs.
    static let backgroundInterval: TimeInterval = 30 * 60
    /// While Usage is on screen: how often it reads again on its own, standing in for a silent
    /// push iOS held back or dropped. Shorter than a Mac's 9-minute heartbeat, so a Mac's check
    /// shows within a couple of minutes of reaching iCloud.
    static let liveInterval: TimeInterval = 2 * 60
    static let connectionRetry: TimeInterval = 15

    private(set) var relayPhase: RelayPhase = .idle
    /// Other collectors' records; this iPhone's own record is left out.
    private(set) var relaySources: [CloudRelay.Source] = []
    private(set) var relayHistories: [String: RelayHistory] = [:]
    private(set) var localStatuses: [Provider: ProviderStatus] = [:]
    private(set) var localCheckedAt: [Provider: Date] = [:]
    /// Connected providers, most urgent first.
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
    /// Providers a Mac reports as signed out or not on a plan.
    private(set) var disconnected: [Reading] = []
    private(set) var lastRefresh: Date?
    private(set) var isRefreshing = false
    private(set) var liveState: LiveState = .off
    @ObservationIgnored private var liveRequestedAt: Date?
    @ObservationIgnored private var liveRetryAt: Date?
    @ObservationIgnored private var liveSessionStart: Date?
    /// Providers with a key on this iPhone.
    private(set) var keyedProviders: [Provider] = []
    /// Plans signed in to on this iPhone: a session in its Keychain, ready or waiting for a new
    /// sign-in after its refresh token was refused.
    private(set) var sessionProviders: [Provider] = []
    /// Sessions whose refresh token was refused (by their owner), waiting for a new sign-in.
    private(set) var refusedSessions: Set<Provider> = []
    /// Plans signed in to here whose session read is paused while a Mac reads them
    /// (`MacCoveragePause`), as the last pass decided.
    private(set) var pausedSessions: Set<Provider> = []
    /// Everything this iPhone reads itself, with a key or a session.
    var localProviders: [Provider] {
        Provider.allCases.filter { keyedProviders.contains($0) || sessionProviders.contains($0) }
    }
    /// Other devices' envelopes and what kind of device each is: iCloud's records once read this
    /// launch, the saved cache's until then. Decides which plans a Mac covers now.
    private(set) var coverage: [PhoneConnect.CoveringSource] = []
    /// The connect screen and its copy (`PhoneConnect.flagKey`). Off by default; off leaves
    /// onboarding, Usage, Settings, and the Watch as they were.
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

    var sampleMode: Bool {
        didSet {
            defaults.set(sampleMode, forKey: Keys.sampleMode)
            rebuild()
        }
    }

    var hasOnboarded: Bool {
        didSet { defaults.set(hasOnboarded, forKey: Keys.onboarded) }
    }

    /// Which providers this iPhone's widgets show, and in what order. Kept in the App Group's
    /// defaults, where the widgets read it; a change redraws them.
    var widgetArrangement: WidgetArrangement {
        didSet {
            guard widgetArrangement != oldValue else { return }
            widgetArrangement.save(to: defaults)
            // One reload once the switching and dragging stops: each one a widget makes counts
            // toward the day's allowance (`WidgetReloadLog`), which decides how often it reloads.
            widgetArrangementReload?.cancel()
            guard allowsExternalEffects else { return }
            widgetArrangementReload = Task { [weak self] in
                try? await Task.sleep(for: Self.widgetArrangementSettle)
                guard !Task.isCancelled, let self else { return }
                self.widgetArrangementReload = nil
                self.platformEffects.reloadWidgets()
            }
        }
    }
    static let widgetArrangementSettle: Duration = .seconds(1.5)

    /// Sends a reload that's still waiting, now: the app is leaving the foreground, and iOS may
    /// not give the wait its time.
    func flushWidgetArrangementReload() {
        guard let pending = widgetArrangementReload else { return }
        pending.cancel()
        widgetArrangementReload = nil
        guard allowsExternalEffects else { return }
        platformEffects.reloadWidgets()
    }
    @ObservationIgnored private var widgetArrangementReload: Task<Void, Never>?

    /// Which alerts to send, and quiet hours. Shared through iCloud with Macs, which can change
    /// them too; the newer copy wins.
    var alertPreferences: AlertPreferences {
        didSet {
            // @Observable moves this observer to the backing storage, so stamping the change
            // below comes back through here; the flag ends that second pass at once.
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
    /// Set while taking a newer copy from iCloud, so it isn't stamped and sent back.
    @ObservationIgnored private var adoptingPreferences = false
    /// Set while stamping a change made on this iPhone with its time.
    @ObservationIgnored private var stampingPreferences = false
    /// Set while quiet hours move to this iPhone's time zone: shared, but not a change of choices.
    @ObservationIgnored private var followingTimeZone = false

    let keys: APIKeyStore
    /// An app-owned test/fixture root may present data and edit isolated preferences only.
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
    /// Plan sessions, in this iPhone app's own Keychain group. Nil when the connect screen is
    /// off or the build can't name that group: then no plan is read, and none can be signed in to.
    let sessions: PhoneSessionStore?
    private let refresher: PhoneSessionRefresher?
    /// How a plan's usage request is sent; tests answer it themselves.
    @ObservationIgnored private let sessionSend: @Sendable (Provider) -> PhoneSessionClient.Send
    let sourceID: String
    @ObservationIgnored private let notificationScheduler: @MainActor @Sendable (UNNotificationRequest) async throws -> Void
    @ObservationIgnored private let platformEffects: MobilePlatformEffects
    @ObservationIgnored private let claimOverride: (@MainActor @Sendable (UsageAlert, Date) async -> Claim)?
    private let relay: CloudRelay?
    private let relayReads: MobileRelayReads?
    private let defaults: UserDefaults
    private let history: HistoryStore
    private let cacheURL: URL?
    private var publishPolicy = RelayPublishPolicy()
    private var lastHistoryHour: Date?
    /// The last save is the Watch's material-change baseline. Widget requests have their own
    /// durable baseline (`WidgetReloadSchedule`).
    @ObservationIgnored private var lastSavedCache: ReadingCache?
    /// How many caches have gone out as a change, for a silent push to say whether one did.
    @ObservationIgnored private var changesGivenOut = 0
    private var rateLimitedUntil: [Provider: Date] = [:]
    /// When each key provider was last called, shared with the widgets.
    private let keyGate: KeyFetchGate
    private let credentialDiscoveryBudget: TimeInterval
    @ObservationIgnored private let keyDiscovery = MobileCredentialDiscovery<[Provider: APIKeyStore.Lookup]>()
    @ObservationIgnored private let sessionDiscovery = MobileCredentialDiscovery<[Provider: PhoneSessionStore.Lookup]>()
    /// iCloud asked to wait (rate limit, busy); reads and writes pause until then.
    private var relayRetryAt: Date?
    private var relayConnectionFailed = false
    @ObservationIgnored private var relayRecovery: Task<Void, Never>?
    private var cloudReadAt: Date?
    private var relaySnapshot: ReadingCache.RelaySnapshot?
    private var alertLedger: AlertLedger
    /// This iPhone's record as iCloud last had it. With the App Group cache, which widgets also
    /// write, it stands in for providers this launch hasn't read (keys not read yet, or resting).
    @ObservationIgnored private var ownRecord: RelayEnvelope?
    /// Whether this launch has read its keys. Until then it doesn't publish: a silent push
    /// launches the app without reading them, and its record would lose those providers.
    @ObservationIgnored private var keysRead = false
    /// Whether the push subscriptions are saved for the current choices; retried each refresh.
    @ObservationIgnored private var subscriptionsCurrent = false
    /// Whether this launch has read iCloud. Until it has, the saved cache's readings from other
    /// devices stand in, so a launch that can't reach it doesn't show only this iPhone's.
    @ObservationIgnored private var relayReadOnce = false
    @ObservationIgnored private var relayGeneration = UUID()
    /// Bound to this store's in-memory account state. A widget may invalidate shared defaults
    /// before the main actor processes that event; never stamp old memory with its new marker.
    @ObservationIgnored private var cacheGeneration: String?
    /// The refresh pass under way, and the one asked for meanwhile, which follows it.
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var queued: Task<Void, Never>?
    @ObservationIgnored private var queuedReadsKeys = false
    /// A fixed clock (tests) the queued pass was asked for on.
    @ObservationIgnored private var queuedNow: Date?
    /// The last refresh that read this iPhone's keys.
    @ObservationIgnored private var lastKeyRefresh: Date?
    /// The alert choices going out to iCloud, and whether they changed again meanwhile.
    @ObservationIgnored private var sharingPreferences: Task<Void, Never>?
    @ObservationIgnored private var shareAgain = false
    /// When this iPhone's choices last reached iCloud. A zone read that began before then may
    /// hold the copy from before, so its choices aren't taken.
    @ObservationIgnored private var preferencesSharedAt: Date?
    /// The run-outs the Watch was last handed, which it shows though widgets don't.
    @ObservationIgnored private var lastHandoverRunOuts: [String: Date] = [:]
    /// Each reading's check as the Watch was last handed it (`WatchHandoffSchedule`).
    @ObservationIgnored private var lastHandoverChecks: [String: Date] = [:]
    /// A pull to refresh asked for meanwhile, carried to the pass that follows.
    @ObservationIgnored private var queuedManual = false
    /// When this launch's last check of each key provider failed.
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
        self.allowsExternalEffects = allowsExternalEffects
        cacheGeneration = PhoneCacheAccess.generation(in: defaults)
        self.notificationScheduler = notificationScheduler
        self.platformEffects = platformEffects
        self.relayReads = relayReads
        self.credentialDiscoveryBudget = credentialDiscoveryBudget
        claimOverride = claimAlert
        self.connectOnIPhone = connectOnIPhone
        // A fixture root never touches this device's sign-ins.
        let sessions = connectOnIPhone && allowsExternalEffects ? sessions : nil
        self.sessions = sessions
        self.sessionSend = sessionSend
        refresher = sessions.map { PhoneSessionRefresher(store: $0, post: sessionRenew) }
        // Before the first handover, so the flag travels with the first readings.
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
        history = HistoryStore(directory: directory)
        self.directory = directory
        alertLedger = AlertLedger.load(from: directory)
        alertPreferences = defaults.data(forKey: Keys.alertPreferences).flatMap { try? JSONDecoder().decode(AlertPreferences.self, from: $0) } ?? AlertPreferences()
        cacheURL = directory?.appendingPathComponent(ReadingCache.fileName)
        sampleMode = defaults.bool(forKey: Keys.sampleMode)
        hasOnboarded = defaults.bool(forKey: Keys.onboarded)
        widgetArrangement = WidgetArrangement.load(from: defaults)
        #if DEBUG
        // Launch arguments (`-sampleMode YES`) land in the standard defaults, not the App Group's.
        let arguments = launchDefaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if let sample = arguments[Keys.sampleMode] as? String { sampleMode = sample == "YES" }
        if let onboarded = arguments[Keys.onboarded] as? String { hasOnboarded = onboarded == "YES" }
        #endif
        // Which providers have keys, as the last launch found; read again, off the main thread,
        // on the first refresh that includes keys.
        keyedProviders = (defaults.array(forKey: Keys.keyedProviders) as? [String] ?? []).compactMap(Provider.init(rawValue:))
        // A plan taken off the allowlist since the last launch (Claude) isn't one of this iPhone's
        // from the first pass: widgets, alerts, and iCloud drop it with the next save.
        let savedSessions = (defaults.array(forKey: Keys.sessionProviders) as? [String] ?? []).compactMap(Provider.init(rawValue:))
        sessionProviders = sessions == nil ? [] : savedSessions.filter { PhoneConnect.productionAllowlist.contains($0) }
        if sessions == nil {
            defaults.removeObject(forKey: Keys.sessionProviders)
        } else if sessionProviders != savedSessions {
            defaults.set(sessionProviders.map(\.rawValue), forKey: Keys.sessionProviders)
        }
        showCachedReadings()
    }

    // MARK: Refresh

    /// Reads the relay and this iPhone's keys. Without `force`, does nothing within a minute of
    /// the last refresh that read them (a silent push in between reads only iCloud, so opening
    /// the app still reads the keys).
    /// - Parameter includeKeys: false for a silent push, which only means a Mac sent new readings.
    /// - Parameter manual: a pull to refresh, which reads plans a Mac covers too (`MacCoveragePause`).
    /// - Parameter now: a fixed clock (tests), which a pass queued behind another runs on too.
    ///   Without one, the time the refresh starts, and a queued pass reads the clock when it does.
    func refresh(force: Bool = false, includeKeys: Bool = true, manual: Bool = false, now fixedNow: Date? = nil) async {
        guard allowsExternalEffects else { return }
        let now = fixedNow ?? .now
        if manual, relayConnectionFailed {
            relayRetryAt = nil
        }
        if !sampleMode, cacheGeneration != PhoneCacheAccess.generation(in: defaults) {
            rebuild(now: now)
        }
        if !force, !isDue(readingKeys: includeKeys, now: now) { return }
        if let running {
            // Asked for during another refresh (a key saved while a silent push is handled, the
            // app opened during one): one more pass follows it, rather than the ask being
            // dropped. It runs in a task of its own, so the other caller's deadline (a push's)
            // doesn't cut it short; this caller stops waiting at its own.
            let next = queuePass(after: running, readsKeys: includeKeys, manual: manual, now: fixedNow)
            _ = await TimeLimit.run(Self.passWait, otherwise: ()) { await next.value }
            return
        }
        // Stamped now, so a request that arrives before the pass starts sees it.
        let previousKeyRefresh = lastKeyRefresh
        lastRefresh = now
        if includeKeys {
            lastKeyRefresh = now
        }
        let pass = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshPass(readsKeys: includeKeys, manual: manual, now: now, clock: { fixedNow ?? .now })
        }
        running = pass
        isRefreshing = true
        // Cancelled with its caller (a push's deadline, background time running out): the checks
        // it cuts short don't count.
        await withTaskCancellationHandler {
            await pass.value
        } onCancel: {
            pass.cancel()
        }
        if pass.isCancelled, includeKeys, lastKeyRefresh == now {
            // Its keys weren't all read, so coming back to the app reads them.
            lastKeyRefresh = previousKeyRefresh
        }
        if running == pass {
            running = nil
            isRefreshing = false
        }
    }

    /// The pass that follows the one running, for everything asked for meanwhile, on the last
    /// fixed clock asked for, if any.
    private func queuePass(after running: Task<Void, Never>, readsKeys: Bool, manual: Bool = false, now: Date?) -> Task<Void, Never> {
        queuedReadsKeys = queuedReadsKeys || readsKeys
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
            let manual = self.queuedManual
            let now = self.queuedNow
            self.queued = nil
            self.queuedReadsKeys = false
            self.queuedManual = false
            self.queuedNow = nil
            // Through `refresh`, in case another pass started first.
            await self.refresh(force: true, includeKeys: readsKeys, manual: manual, now: now)
        }
        queued = task
        return task
    }

    /// While Usage is on screen with the app in front: an ordinary refresh every `interval`, until
    /// the caller's task is cancelled (the tab goes away or the app goes to the background).
    /// Ordinary, so the minute between key reads, each key's spacing and sign-in's five minutes,
    /// and iCloud's back-off all still hold. It waits first: coming forward already refreshed.
    func keepCurrent(
        interval: TimeInterval = MobileStore.liveInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) async {
        while !Task.isCancelled {
            do {
                try await sleep(interval)
            } catch {
                return
            }
            await refresh()
        }
    }

    /// Whether a refresh that isn't forced is due: a minute after the last one that read what
    /// this one would. One dated later than now means the clock was set back since.
    private func isDue(readingKeys: Bool, now: Date) -> Bool {
        guard let last = readingKeys ? lastKeyRefresh : lastRefresh else { return true }
        return !(0..<Self.foregroundInterval).contains(now.timeIntervalSince(last))
    }

    private func refreshPass(readsKeys: Bool, manual: Bool = false, now: Date, clock: @escaping @Sendable () -> Date) async {
        // Readings the widgets took since the last refresh, before this one's newer ones.
        history.takePending(now: now)
        async let relayRead: Void = readRelayAndPresent(now: now, clock: clock)
        async let keyRead: Void = readsKeys ? readKeys(now: now) : ()
        async let sessionRead: Void = readsKeys ? readSessions(now: now, manual: manual) : ()
        _ = await (relayRead, keyRead, sessionRead)
        guard !Task.isCancelled else { return }

        followTimeZone()
        rebuild(now: clock())
        // Before the pass ends, so a push handler or intent doesn't return first.
        await liveActivityUpdate?.value
        await publish(now: now)
        await sendAlerts(now: now)
        history.saveIfNeeded()
        // A silent push has seconds in the background: the upkeep waits for a full refresh.
        guard readsKeys else { return }
        await pruneEvents(now: now)
        // Last, so readings show first; claims meanwhile go by the last launch's answer.
        if relayPhase == .ready, !subscriptionsCurrent {
            await prepareNotifications()
        }
    }

    private func readRelayAndPresent(now: Date, clock: @escaping @Sendable () -> Date) async {
        await readRelay(now: now, clock: clock)
        guard !Task.isCancelled, relay != nil || relayReads != nil else { return }
        rebuild(now: clock())
    }

    private func readRelay(now: Date, clock: @escaping @Sendable () -> Date) async {
        guard let reads = relayAccess else {
            relayPhase = .unavailable
            return
        }
        if isWaitingForRelay(now) { return }
        let generation = relayGeneration
        if relaySources.isEmpty {
            relayPhase = .loading
        }
        var byName: Task<CloudRelay.SourceRead?, Never>?
        defer { byName?.cancel() }
        do {
            let account = try await Self.iCloud { try await reads.accountStatus() }
            guard relayGeneration == generation, !Task.isCancelled else { return }
            switch account {
            case .available:
                break
            case .noAccount:
                SyncHealthLog.record(.cloudRead, .noAccount, in: defaults)
                resetRelayAccount(phase: .noAccount)
                return
            default:
                // Signed in, but iCloud can't be used now (unsure, to be verified, restricted):
                // that's said as it is, not as signed out, and what was read stays.
                SyncHealthLog.record(.cloudRead, .unavailable, in: defaults)
                relayPhase = .failed(RelayErrorPolicy.unusableAccount(account) ?? "Couldn't reach iCloud.")
                return
            }
            let names = RelaySourceRefresh.names(in: relaySnapshot)
            if let read = reads.sources, !names.isEmpty {
                byName = Task { try? await Self.iCloud { try await read(names) } }
            }
            let readStartedAt = Date()
            let contents = try await Self.iCloud { try await reads.contents() }
            guard relayGeneration == generation, !Task.isCancelled else { return }
            let sources = keepingNewer(contents.sources, now: clock())
            ownRecord = sources.first { $0.id == sourceID }?.envelope
            relaySources = sources.filter { $0.id != sourceID }
            relayHistories = contents.histories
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
                // Deleted in iCloud settings: known to hold nothing, so the saved cache's readings
                // don't stand in, and nothing is sent until the user starts again.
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
            if Self.allowsSourcesByName(after: error), let read = await byName?.value,
               relayGeneration == generation, !Task.isCancelled, adoptSourcesByName(read, now: clock()) {
                SyncHealthLog.record(.cloudRead, read.isComplete ? .ok : .failed, in: defaults)
                scheduleRelayRecovery()
                return
            }
            handleRelayError(error, now: clock())
            scheduleRelayRecovery()
        }
    }

    private var relayAccess: MobileRelayReads? {
        let known = RelaySourceRefresh.names(in: relaySnapshot) + [sourceID]
        return relayReads ?? relay.map { relay in
            MobileRelayReads(accountStatus: { try await relay.accountStatus() }, contents: { try await relay.contents(known: known) },
                             sources: { try await relay.sources(named: $0) },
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
        guard allowsExternalEffects, !sampleMode, let reads = relayAccess, let read = reads.sources,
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
            do { try await sleep(answered && !settling ? Self.livePoll : Self.askingPoll) } catch { return }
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

    /// An Apple Account change must remove the previous account's readings immediately, even
    /// if the next account's first fetch fails. Device-local provider keys stay on this iPhone.
    func accountChanged() {
        running?.cancel()
        queued?.cancel()
        queued = nil
        queuedReadsKeys = false
        queuedNow = nil
        lastKeyRefresh = nil
        resetRelayAccount(phase: relay == nil ? .unavailable : .idle)
        rebuild()
    }

    private func resetRelayAccount(phase: RelayPhase, invalidateCache: Bool = true) {
        // The shared fence may already be closed by an observer. Retain only this store's
        // device-local source; no remote reading from that quarantined cache is carried over.
        let previous = cacheURL.flatMap(ReadingCache.load).flatMap {
            !$0.isSample && $0.accountGeneration == cacheGeneration ? $0 : nil
        }
        let retainedLocal = previous?.localSource?.envelope.providers
            ?? previous?.items.filter { $0.source == Self.localLabel }.map(\.provider) ?? []
        if invalidateCache { PhoneCacheAccess.invalidate(in: defaults) }
        cacheGeneration = PhoneCacheAccess.generation(in: defaults)
        relayGeneration = UUID()
        relaySources = []
        relayHistories = [:]
        ownRecord = retainedLocal.isEmpty ? nil : RelayEnvelope(producer: "iphone", appVersion: TokenroomIdentity.version,
                                                               checkedAt: .now, providers: retainedLocal)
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
        unclaimed = []
        defaults.set(false, forKey: Keys.published)
        defaults.set(false, forKey: Keys.alertPreferencesShared)
        defaults.set(false, forKey: Keys.alertsFiltered)
        defaults.removeObject(forKey: Keys.prunedAt)
        relayPhase = phase
    }

    /// The saved real readings for a Watch request, after its phone refresh finishes.
    var watchReadings: ReadingCache? {
        guard !sampleMode, let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults), !cache.isSample else { return nil }
        return cache.applyingLocalBudgetReferences(in: defaults)
    }

    /// The alert choices this iPhone last knew to match iCloud. What differs from them here is a
    /// change made here that iCloud doesn't have yet.
    private var preferencesBase: AlertPreferences? {
        get { defaults.data(forKey: Keys.alertPreferencesBase).flatMap { try? RelayEnvelope.decoder.decode(AlertPreferences.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? RelayEnvelope.encoder.encode($0) }, forKey: Keys.alertPreferencesBase) }
    }

    /// Takes what a Mac changed in the shared alert choices. A change made here that iCloud
    /// doesn't have yet stays, on top, and goes out with `shareAlertPreferences`.
    private func adoptPreferences(_ remote: AlertPreferences?, readStartedAt: Date) {
        // While choices are going out, what they resolve to is taken when that's done; a read
        // that began before they last reached iCloud may hold the copy from before.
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

    /// Uses choices that came from iCloud (or were merged with them), without stamping them as a
    /// change made here.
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

    /// Quiet hours follow this iPhone, which goes where its owner goes: the shared choices take
    /// its time zone when it changes, so a Mac holds alerts for the same night. Not a change of
    /// choices, so it isn't stamped as one. Only when this iPhone's zone changes: two iPhones in
    /// different zones don't take turns rewriting it.
    private func followTimeZone() {
        let zone = TimeZone.current.identifier
        guard !sampleMode, defaults.string(forKey: Keys.followedTimeZone) != zone else { return }
        defaults.set(zone, forKey: Keys.followedTimeZone)
        guard alertPreferences.timeZoneID != zone else { return }
        followingTimeZone = true
        alertPreferences.timeZoneID = zone
        followingTimeZone = false
    }

    /// The choices as this iPhone applies them: quiet hours where it is now.
    private var preferencesHere: AlertPreferences {
        var preferences = alertPreferences
        preferences.timeZoneID = TimeZone.current.identifier
        return preferences
    }

    /// How long a refresh waits for any one iCloud call.
    static let iCloudBudget: TimeInterval = 20

    private struct ICloudTimeout: Error {}

    /// `work`'s answer within `iCloudBudget`, or `ICloudTimeout`: a call that never answers
    /// (account status, say, which ignores cancellation) counts as iCloud being unreachable
    /// rather than holding this refresh, and every one queued behind it, forever.
    private static func iCloud<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let result = await TimeLimit.run(iCloudBudget, otherwise: Result<T, any Error>.failure(ICloudTimeout())) {
            do {
                return .success(try await work())
            } catch {
                return .failure(error)
            }
        }
        // Let go because the refresh was cancelled (a push's deadline): not iCloud's doing.
        if case .failure(let error) = result, error is ICloudTimeout, Task.isCancelled {
            throw CancellationError()
        }
        return try result.get()
    }

    /// Whether iCloud asked to wait. A wait further off than an hour means the clock was set back
    /// since it was saved.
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
        case .paused(let message), .failed(let message):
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

    /// One bounded retry after the network is still coming up on activation. A failed retry
    /// leaves the ordinary foreground loop in charge; CloudKit's own waits are never bypassed.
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

    private func readKeys(now: Date) async {
        let keys = self.keys
        guard let lookups = await keyDiscovery.read(within: credentialDiscoveryBudget, operation: {
            await BlockingIO.run {
                Provider.allCases.filter(\.readsWithKey).reduce(into: [Provider: APIKeyStore.Lookup]()) { lookups, provider in
                    lookups[provider] = keys.lookup(for: provider)
                }
            }
        }), !Task.isCancelled else { return }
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
        // Shared with the widgets: Anthropic's cost report allows a call every 15 minutes,
        // pull to refresh or not, and a 429 holds every caller off.
        let gate = keyGate
        var claims: [Provider: KeyFetchGate.FetchClaim] = [:]
        for provider in providers where !unreadable.contains(provider) {
            if let until = rateLimitedUntil[provider], until > now { continue }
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
                // Cut short (background time ran out): not a failure, and not a call, so the
                // next refresh asks again and a saved reading stands in meanwhile.
                if Task.isCancelled, case .failure = result {
                    if let claim = claims[provider] { gate.restoreAttempt(claim) }
                    if localStatuses[provider] == .loading {
                        localStatuses[provider] = nil
                    }
                    continue
                }
                apply(provider, result: result, now: now)
            }
        }
    }

    /// Reads the plans signed in to on this iPhone, each with its session (Grok Bot with Cursor's),
    /// renewed first when it's due. Spaced and held off after a 429 like the key providers. A
    /// session whose refresh token was refused shows as signed out, asking to sign in again,
    /// without a call. A plan that rides on another's sign-in and isn't on that plan (Grok Bot
    /// without it on the Cursor plan) is left out quietly, and asked about again once a day.
    /// A plan a Mac reads is left alone meanwhile (`MacCoveragePause`), unless `manual`.
    private func readSessions(now: Date, manual: Bool = false) async {
        guard let sessions, let refresher else { return }
        let owners = Array(Set(PhoneSignIn.providers.map(PhoneSignIn.sessionOwner)))
        guard let lookups = await sessionDiscovery.read(within: credentialDiscoveryBudget, operation: {
            await BlockingIO.run {
                owners.reduce(into: [Provider: PhoneSessionStore.Lookup]()) { lookups, owner in
                    lookups[owner] = sessions.lookup(for: owner)
                }
            }
        }), !Task.isCancelled else { return }
        // A Keychain that couldn't be read now (locked, busy) isn't a sign-out: a plan listed
        // before stays listed, and is read on the next pass.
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
            if let until = rateLimitedUntil[provider], until > now { return true }
            if let last = gate.lastAttempt(provider), (0..<PhoneSignIn.minimumInterval).contains(now.timeIntervalSince(last)) { return true }
            return gate.isResting(provider, now: now)
        }
        let wasPaused = Set((defaults.array(forKey: MacCoveragePause.defaultsKey) as? [String] ?? []).compactMap(Provider.init(rawValue:)))
        let coverage = coverage
        let decided = Set(signedIn.filter { provider in
            MacCoveragePause.remembered(macAge: PhoneConnect.macReadingAge(provider, sources: coverage, now: now),
                                        wasPaused: wasPaused.contains(provider))
        })
        // A pull to refresh reads every plan this pass but keeps the decision for the next one.
        let paused = manual ? [] : decided
        if decided != wasPaused {
            logger.notice("session reads paused for a Mac: \(decided.count, privacy: .public)")
        }
        pausedSessions = paused
        defaults.set(decided.isEmpty ? nil : decided.map(\.rawValue).sorted(), forKey: MacCoveragePause.defaultsKey)
        let plan = PhoneSignIn.plansToRead(signedIn: signedIn, notOnPlan: skipped, now: now, paused: paused, isHeldOff: heldOff)
        let providers = plan.listed
        let recheck = plan.rechecks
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
        // A host that turned down the sign-in's client says so in its own words.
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
        // Spacing and Retry-After shared with every launch, as the key providers' are.
        var claims: [Provider: KeyFetchGate.FetchClaim] = [:]
        for provider in plan.due where !refused.contains(provider) && !unreadable.contains(PhoneSignIn.sessionOwner(for: provider)) {
            claims[provider] = gate.claim(provider, at: now)
        }
        guard !claims.isEmpty else { return }
        // A renewal cut off mid-request leaves the session waiting for a new sign-in: ask iOS for
        // the time to finish if the app leaves the foreground meanwhile.
        let endBackgroundWork = platformEffects.beginBackgroundWork("Plan readings")
        defer { endBackgroundWork() }
        var newlySkipped: [Provider: Date] = [:]
        var onPlanAgain: Set<Provider> = []
        let sessionSend = sessionSend
        await withTaskGroup(of: (Provider, Result<QuotaSnapshot, ProviderError>).self) { group in
            for (provider, claim) in claims {
                if localStatuses[provider] == nil, !recheck.contains(provider) {
                    localStatuses[provider] = .loading
                }
                let client = PhoneSessionClient(provider: provider, store: sessions, send: sessionSend(provider))
                let reader = PhoneSessionReader(client: client, refresher: refresher)
                // A renewal and the reading after it: twice a key's budget. A renewal cut short
                // still finishes in the refresher, which keeps the new tokens; the claim records
                // the answer (a 429's wait) when the work ends, whenever that is.
                group.addTask {
                    await (provider, TimeLimit.run(2 * TokenroomHTTP.fetchBudget, otherwise: .failure(.unreachable)) {
                        let result = await reader.read(now: now)
                        gate.complete(claim, result: result, at: now)
                        return result
                    })
                }
            }
            for await (provider, result) in group {
                if Task.isCancelled, case .failure = result {
                    if let claim = claims[provider] { gate.restoreAttempt(claim) }
                    if localStatuses[provider] == .loading {
                        localStatuses[provider] = nil
                    }
                    continue
                }
                // Not on the plan it rides on, or a daily recheck that didn't get an answer: out
                // again, asked about tomorrow.
                let notEntitled: Bool = if case .failure(.notEntitled) = result { true } else { false }
                let recheckFailed: Bool = if recheck.contains(provider), case .failure = result { true } else { false }
                if PhoneSignIn.sessionOwner(for: provider) != provider, notEntitled || recheckFailed {
                    newlySkipped[provider] = now
                    localStatuses[provider] = nil
                    localCheckedAt[provider] = nil
                    localFailedAt[provider] = nil
                    setSessionProviders(sessionProviders.filter { $0 != provider })
                    continue
                }
                if case .success = result {
                    onPlanAgain.insert(provider)
                }
                apply(provider, result: result, now: now)
            }
        }
        // Only this pass's own findings: a sign-in made meanwhile may have cleared the list.
        var current = notOnPlan
        current.merge(newlySkipped) { $1 }
        for provider in onPlanAgain { current[provider] = nil }
        notOnPlan = current
    }

    /// Plans left out because they weren't on the plan they ride on, and when that was found.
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

    /// Readings are kept as read; the budget or reference set on this iPhone is applied when
    /// they're shown, so changing it shows at once, without a new call.
    private func apply(_ provider: Provider, result: Result<QuotaSnapshot, ProviderError>, now: Date) {
        switch result {
        case .success(let raw):
            localStatuses[provider] = .live(raw)
            localCheckedAt[provider] = raw.fetchedAt
            localFailedAt[provider] = nil
            rateLimitedUntil[provider] = nil
            history.record(raw.applyingBudget(reference: budgetReference(for: provider)), now: now)
        case .failure(let error):
            let next = ProviderStatus.failure(error, cached: localStatuses[provider]?.snapshot, lastChecked: localCheckedAt[provider], now: now)
            if let until = ProviderStatus.retryDate(after: error, now: now) {
                rateLimitedUntil[provider] = until
            }
            localStatuses[provider] = next
            localFailedAt[provider] = now
        }
    }

    /// A reading with the budget or reference set on this iPhone now.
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

    // MARK: Merged readings

    private func showCachedReadings() {
        if sampleMode {
            rebuild()
            return
        }
        guard let cacheURL, let saved = PhoneCacheAccess.load(at: cacheURL, defaults: defaults), !saved.isSample else { return }
        let cache = saved.applyingLocalBudgetReferences(in: defaults)
        storedReadings = cache.items.map { Reading($0) }
        coverage = cache.carriedSources(excluding: Self.localLabel).map(\.source).covering
        // Delivery still compares against what widgets/the Watch last received on disk, so
        // removing an ambiguous legacy meter is propagated on the next successful cache save.
        lastSavedCache = saved
        cloudReadAt = saved.cloudReadAt
        lastHandoverRunOuts = saved.runOuts
        lastHandoverChecks = WatchHandoffSchedule.checks(in: saved)
    }

    func ageReadings(at date: Date) { presentationNow = date }

    /// A widget can finish a newer complete cloud read while this app is suspended. Adopt its
    /// exact membership, including removals, without treating a failed app request as success.
    @discardableResult
    private func reconcileCachedRelay(now: Date) -> Bool {
        guard let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults), !cache.isSample,
              let snapshot = cache.relaySnapshot
        else { return false }
        guard !relayReadOnce || (relaySnapshot?.checkedAt ?? cloudReadAt).map({
            ReadingFreshness.ownOrdering(snapshot.checkedAt, now: now) > ReadingFreshness.ownOrdering($0, now: now)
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
            let cache = SampleData.cache(now: now)
            storedReadings = cache.items.map { Reading($0, now: now) }
            disconnected = []
            coverage = []
            saveCache(cache)
            return
        }

        if cacheGeneration != PhoneCacheAccess.generation(in: defaults) {
            // Independent app/widget observers can rotate the shared marker in either order.
            // Clear the old account state before adopting their marker, rather than rejecting
            // every future save or relabelling the old remote readings as current.
            running?.cancel()
            queued?.cancel()
            queued = nil
            queuedReadsKeys = false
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
            // iCloud hasn't answered this launch (offline, a CloudKit error): the other devices'
            // readings from the saved cache stay, rather than leaving only this iPhone's in the
            // app, the widgets, and on the Watch.
            for carried in previous.carriedSources(excluding: Self.localLabel) {
                sources.append(carried.source)
                histories[carried.source.id] = carried.history
            }
        }
        coverage = sources.covering
        let own = localEnvelope(now: now)
        if !own.providers.isEmpty {
            sources.append(RelayMerge.Source(id: sourceID, label: Self.localLabel, envelope: own, kind: .thisPhone))
            histories[sourceID] = RelayHistory(series: history.weeks)
        }
        let output = ReadingAssembler.assemble(sources: sources, histories: histories, now: now)
        var cache = ReadingCache(savedAt: now, isSample: false, items: output.connected)
        cache.cloudReadAt = cloudReadAt
        cache.relaySnapshot = relaySnapshot
        // This phone owns its source membership even before an iCloud publish succeeds. An
        // empty envelope is authoritative too: a removed key must not return on the Watch.
        cache.localSource = ReadingCache.SourceSnapshot(RelayMerge.Source(
            id: sourceID, label: Self.localLabel, envelope: own, kind: .thisPhone
        ))
        guard let shown = saveCache(cache)?.items else { return }
        storedReadings = shown.map { Reading($0, now: now) }
        disconnected = output.disconnected.map { Reading($0, now: now) }
        guard allowsExternalEffects else { return }
        let providers = shown.map(\.provider)
        let preferences = preferencesHere
        let samples = recentSamples(for: providers)
        let previous = liveActivityUpdate
        let effects = platformEffects
        liveActivityUpdate = Task {
            await previous?.value
            await effects.updateLiveActivities(providers, preferences, samples, now)
        }
    }

    /// This iPhone's recent readings by provider id, then window id. Its own readings carry no
    /// measured pace, so a run-out is projected from these; a Mac's reading carries its own.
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

    /// Saves readings and independently decides delivery to the Watch and widget timelines.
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
        // The Watch has its own check cadence. Widget delivery below compares with its durable
        // last reload request, since a file save alone never updates a WidgetKit timeline.
        let previous = lastSavedCache
        lastSavedCache = cache
        let changed = cache.materialHash(at: cache.savedAt) != previous?.materialHash(at: cache.savedAt)
        let runOuts = cache.runOuts
        let checks = WatchHandoffSchedule.checks(in: cache)
        // The Watch shows a Mac's measured run-out, which widgets don't: one that moved an
        // hour goes to it too. So do checks that found the same numbers, once one has moved
        // half an hour: the Watch fades a reading an hour after the check it holds.
        let handover = changed || RelayPublishPolicy.runOutsMoved(runOuts, since: lastHandoverRunOuts)
                || WatchHandoffSchedule.checksMoved(checks, since: lastHandoverChecks)
        // Sample readings stay on this iPhone; the Watch keeps showing real ones.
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

    /// Reconcile even after process death, including a cache written by the widget extension.
    func becameActive(now: Date = .now) {
        guard allowsExternalEffects else { return }
        if relayConnectionFailed {
            relayRetryAt = nil
            lastRefresh = nil
            lastKeyRefresh = nil
        }
        if reconcileCachedRelay(now: now) {
            rebuild(now: now)
        }
        if let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults) {
            reloadWidgets(for: cache, at: now, background: false)
        }
    }

    func reading(id: String) -> Reading? {
        readings.first { $0.id == id } ?? disconnected.first { $0.id == id }
    }

    /// When the oldest shown provider was last successfully checked.
    var lastChecked: Date? {
        readings.compactMap { $0.provider.checkedAt ?? $0.provider.fetchedAt }.min()
    }

    var oldestLiveChecked: Date? {
        readings.filter(\.provider.isLive).compactMap { $0.provider.checkedAt ?? $0.provider.fetchedAt }.min()
    }

    /// Where readings came from, e.g. "Mac" or "Mac and This iPhone".
    var sourceSummary: String? {
        let labels = Array(Set(readings.map(\.source))).sorted()
        switch labels.count {
        case 0: return nil
        case 1: return labels[0]
        default: return labels.dropLast().joined(separator: ", ") + " and " + labels[labels.count - 1]
        }
    }

    /// What the iPhone offers for a provider now: a key, a Mac's reading, or a reason.
    func connectAction(for provider: Provider, now: Date = .now) -> PhoneConnect.Action {
        PhoneConnect.action(for: provider, sources: coverage, now: now)
    }

    /// The plans the connect screen lists: those that need a Mac, and those a Mac covers now.
    func connectList(now: Date = .now) -> [(provider: Provider, action: PhoneConnect.Action)] {
        PhoneConnect.connectList(sources: coverage, now: now)
    }

    var needsNewerApp: Bool {
        relaySources.contains(where: \.needsNewerApp)
    }

    // MARK: This iPhone as a source

    /// Readings older than this don't stand in for a provider (the merge's own limit).
    private static let standInLimit = RelayMerge.maxSourceAge

    /// This iPhone's providers, each at its newest reading: what this launch read with its keys,
    /// or what its iCloud record or the App Group cache (which widgets also write) has, so none
    /// drops out, turns into "loading", or goes back to an older reading in between. A key that
    /// stopped working (signed out, expired, not on the plan) shows as that, whatever is saved.
    /// Saved readings take the budget or reference set now.
    private func localEnvelope(now: Date) -> RelayEnvelope {
        let saved = savedOwnReadings(now: now)
        let owned = keysRead || defaults.array(forKey: Keys.keyedProviders) != nil
            ? localProviders
            : Provider.allCases.filter { saved.readings[$0.rawValue] != nil || saved.statuses[$0.rawValue] != nil }
        let providers = owned.map { provider -> RelayProvider in
            let standIn = saved.readings[provider.rawValue]?.applyingBudget(reference: budgetReference(for: provider))
            guard let status = localStatuses[provider], status != .loading else {
                // Not called this launch (resting, a 429 wait, a silent push): with no reading to
                // stand in, the status it last had says why (a key refused, a 429 before any
                // reading), rather than "loading", which reads as not connected for no reason.
                return standIn ?? saved.statuses[provider.rawValue] ?? RelayProvider(provider: provider, status: .loading, checkedAt: nil)
            }
            let mine = RelayProvider(provider: provider, status: budgeted(status, for: provider), checkedAt: localCheckedAt[provider])
            // One dated ahead of the clock (saved before it was set back) never beats a reading
            // this launch took.
            guard var standIn, !["signedOut", "expired", "notEntitled"].contains(mine.state),
                  let standInTime = Self.readingTime(standIn),
                  Self.readingTime(mine).map({ ReadingFreshness.ownOrdering(standInTime, now: now) > $0 }) ?? true
            else { return mine }
            if !mine.isLive, let failedAt = localFailedAt[provider], failedAt > standInTime {
                // This launch's check failed (offline, busy, rate limited) after the saved
                // reading was taken: it stands in with that failure, so it's shown faded, isn't
                // followed or relayed as live, and doesn't beat a fresher reading from another
                // device. One a widget took after the failure shows as it is.
                standIn.state = mine.state
                standIn.message = mine.message
            }
            return standIn
        }
        return RelayEnvelope(producer: "iphone", appVersion: TokenroomIdentity.version, checkedAt: now, providers: providers)
    }

    /// The newest reading of each of this iPhone's providers in its iCloud record and the cache,
    /// up to a week old, and for those with none, the status they were last relayed or saved with.
    /// One dated ahead of the clock (saved before it was set back) is never the newer one.
    private func savedOwnReadings(now: Date) -> (readings: [String: RelayProvider], statuses: [String: RelayProvider]) {
        let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults)
        let cached = cache.map {
            $0.isSample ? [] : ($0.localSource?.envelope.providers
                ?? $0.items.filter { $0.source == Self.localLabel }.map(\.provider))
        } ?? []
        var newest: [String: RelayProvider] = [:]
        for provider in (ownRecord?.providers ?? []) + cached {
            guard let time = Self.readingTime(provider), now.timeIntervalSince(time) < Self.standInLimit else { continue }
            if let kept = newest[provider.id], let keptTime = Self.readingTime(kept),
               ReadingFreshness.ownOrdering(keptTime, now: now) >= ReadingFreshness.ownOrdering(time, now: now) { continue }
            newest[provider.id] = provider
        }
        // A key refused or rate limited before its first reading is relayed and saved without a
        // time; its envelope's time says how old that is, and the newer envelope's status wins.
        let envelopes = [ownRecord, cache?.isSample == false ? cache?.localSource?.envelope : nil]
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

    /// Relays what this iPhone read with its keys and sessions, so the Watch and other devices can
    /// show it. Once this iPhone has published, it keeps its record current, even when that's empty.
    private func publish(now: Date) async {
        let generation = relayGeneration
        // Keys and sessions are read in the same pass, so `keysRead` covers both.
        guard let relay, relayPhase == .ready, !sampleMode, keysRead else { return }
        let published = defaults.bool(forKey: Keys.published)
        guard !localProviders.isEmpty || published else { return }
        var sending = localEnvelope(now: now)
        // One still waiting for its first check says nothing yet: sent as "loading", other
        // devices would list it as not connected, for no reason they could show.
        sending.providers.removeAll(where: \.isAwaitingFirstReading)
        let envelope = sending
        if let relayRetryAt, relayRetryAt > now { return }
        if let liveRetryAt, liveRetryAt > now { return }
        if publishPolicy.isDue(envelope, now: now) {
            do {
                let sourceID = sourceID
                try await Self.iCloud { try await relay.publish(sourceID: sourceID, kind: "iphone", label: "iPhone", envelope: envelope) }
                guard generation == relayGeneration, !Task.isCancelled else { return }
                publishPolicy.didSend(envelope, at: now)
                defaults.set(true, forKey: Keys.published)
                SyncHealthLog.record(.cloudWrite, .ok, in: defaults)
            } catch {
                guard generation == relayGeneration, !Task.isCancelled else { return }
                SyncHealthLog.record(.cloudWrite, error is ICloudTimeout ? .timedOut : .failed, in: defaults)
                logger.error("relay publish failed: \(String(describing: error), privacy: .public)")
                handleRelayError(error, now: now)
                return
            }
        }
        guard generation == relayGeneration, !Task.isCancelled else { return }
        let hour = UsageHistory.hourStart(now)
        let relayHistory = history.relayHistory(for: localProviders)
        guard lastHistoryHour != hour, !relayHistory.series.isEmpty else { return }
        do {
            let sourceID = sourceID
            try await Self.iCloud { try await relay.publishHistory(sourceID: sourceID, history: relayHistory) }
            guard generation == relayGeneration, !Task.isCancelled else { return }
            lastHistoryHour = hour
        } catch {
            logger.error("relay history failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Alerts

    /// Alerts for what only this iPhone reads, with its keys and sessions. A provider a Mac also reports live
    /// gets its alert from that Mac, through iCloud, so one crossing makes one notification.
    /// These are local: iCloud doesn't notify the device that saved a record.
    private func sendAlerts(now: Date) async {
        guard !sampleMode, !localStatuses.isEmpty else { return }
        await claimShownAlerts(now: now)
        // Only Macs count (two iPhones with the same key would each wait for the other), and only
        // for windows they meter: a balance with a reference set on this iPhone but not on the
        // Mac is this iPhone's to alert for.
        // Windows by the name this version gives them: a Mac on 2.0.0 names Copilot's month
        // `ai_credits` when it reads it with a token.
        let windowKey = { (provider: String, window: String) in
            provider + "/" + CopilotBilling.currentWindowID(provider: provider, window: window)
        }
        var coveredWindows = Set<String>()
        var coveredProviders = Set<String>()
        for envelope in relaySources.compactMap(\.envelope) where envelope.producer == "mac" && now.timeIntervalSince(envelope.checkedAt) < 3600 {
            for provider in envelope.providers where provider.isLive {
                coveredProviders.insert(provider.id)
                for window in provider.windows where window.isMetered {
                    coveredWindows.insert(windowKey(provider.id, window.id))
                }
            }
        }
        let isCovered = { (alert: UsageAlert) -> Bool in
            guard let window = alert.window else { return coveredProviders.contains(alert.provider) }
            return coveredWindows.contains(windowKey(alert.provider, window))
        }
        // Every provider this launch read keeps the ledger current (saved stand-ins could take it
        // back in time). Alerts a Mac covers come from that Mac, so here they stay pending:
        // claimed if the Mac goes quiet, dropped after 18 hours. Quiet hours are this iPhone's.
        let preferences = preferencesHere
        let read = localProviders.compactMap { provider in
            localStatuses[provider].map { RelayProvider(provider: provider, status: budgeted($0, for: provider), checkedAt: localCheckedAt[provider]) }
        }
        alertLedger.process(read, preferences: preferences, samples: recentSamples(for: read), now: now)
        // Urgent ones now; the rest when quiet hours end.
        let due = alertLedger.due(preferences: preferences, now: now).filter { !isCovered($0) }
        // Persist pending alerts before delivery can suspend or the background deadline expires.
        alertLedger.save(to: directory)
        _ = await deliverAlerts(due, now: now)
    }

    /// Claim and schedule each alert, committing every accepted delivery before the next await.
    /// Cancellation stops further schedules, but a schedule already accepted stays acknowledged.
    /// Scheduling failures stay pending and are not later claimed as notifications shown.
    func deliverAlerts(_ due: [UsageAlert], now: Date) async -> [String] {
        guard allowsExternalEffects else { return [] }
        let generation = relayGeneration
        var accepted: [String] = []
        for alert in due {
            guard generation == relayGeneration else { return accepted }
            guard !Task.isCancelled else { return accepted }
            guard alertLedger.sent[alert.id] == nil else { continue }
            let claimed = await claim(alert, now: now)
            // Finish this device-local alert after an account change; the next alert must wait
            // for a new pass. Plain cancellation still stops an unstarted physical schedule.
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
            // Provider keys and the alert ledger belong to this device. Neither account changes
            // nor cancellation can undo a confirmed delivery. An old account's own claim must
            // be claimed again when its physical notification was accepted across the switch.
            if delivered {
                if needsClaim {
                    var shown = unclaimed
                    if !shown.contains(where: { $0.alert.id == alert.id }) {
                        shown.append(ShownAlert(alert: alert, shownAt: now))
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
        /// Show it: this iPhone's record now stands for the alert, or another iPhone's does, which
        /// showed it there without a push reaching this one.
        case ours
        /// A Mac's record was there first; its notification came through iCloud.
        case taken
        /// iCloud couldn't be asked, or the alert subscription doesn't filter by kind yet (so a
        /// record of this iPhone's own would come back to it): show it, and claim it later.
        case unasked
    }

    private func claim(_ alert: UsageAlert, now: Date) async -> Claim {
        if let claimOverride { return await claimOverride(alert, now) }
        guard let relay, relayPhase == .ready, defaults.bool(forKey: Keys.alertsFiltered) else { return .unasked }
        do {
            // A balance crossing announced on the other side of midnight (UTC) went out under
            // that day's name; it isn't news again under this one's.
            if try await Self.iCloud({ try await relay.wentOutOnANeighbouringDay(alert, now: now) }) {
                return .taken
            }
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

    /// An alert shown before it could be claimed.
    private struct ShownAlert: Codable {
        var alert: UsageAlert
        var shownAt: Date
    }

    private var unclaimed: [ShownAlert] {
        get { defaults.data(forKey: Keys.unclaimedAlerts).flatMap { try? JSONDecoder().decode([ShownAlert].self, from: $0) } ?? [] }
        set { defaults.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: Keys.unclaimedAlerts) }
    }

    /// Claims alerts shown while iCloud was away, so a Mac that sees the same crossing later
    /// only updates the record and doesn't alert again. Ones older than 18 hours are dropped.
    private func claimShownAlerts(now: Date) async {
        let generation = relayGeneration
        let shown = unclaimed.filter { now.timeIntervalSince($0.shownAt) < AlertLedger.pendingLifetime }
        guard let relay, relayPhase == .ready, defaults.bool(forKey: Keys.alertsFiltered), !shown.isEmpty else {
            unclaimed = shown
            return
        }
        var left: [ShownAlert] = []
        for item in shown {
            guard generation == relayGeneration, !Task.isCancelled else { return }
            do {
                let alert = item.alert
                _ = try await Self.iCloud { try await relay.claimAlert(alert) }
            } catch {
                left.append(item)
            }
        }
        guard generation == relayGeneration, !Task.isCancelled else { return }
        unclaimed = left
    }

    private func notify(_ alert: UsageAlert) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.threadIdentifier = alert.provider
        // Not time-sensitive: that needs an entitlement, and alerts a Mac sends through iCloud
        // can't be; urgent ones already skip quiet hours.
        content.interruptionLevel = .active
        do {
            try await notificationScheduler(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
            return true
        } catch {
            logger.error("notification not scheduled: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Lets Macs follow this iPhone's choices, laid over the newest shared copy so a choice a Mac
    /// made since the last read stays. One round at a time: a change made while one goes out
    /// follows in another. Retried on the next refresh if iCloud is away.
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
            // Here, not after the wait below: a caller arriving now starts a round of its own.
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
                // Changed again while this went out: that change stays, on top of what went
                // out, and follows in the next round.
                take(AlertPreferences.merged(base: local, local: alertPreferences, remote: resolution.preferences))
                shareAgain = true
            }
        } catch {
            logger.error("alert preferences not shared: \(String(describing: error), privacy: .public)")
        }
    }

    /// Alert records are only needed until their notification goes out. Once a day, those older
    /// than two weeks are deleted.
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

    /// Deletes every Tokenroom record in iCloud, from every device. Macs with sync on send fresh
    /// readings on their next check.
    func deleteICloudData() async throws {
        guard let relay else { return }
        try await relay.deleteAllData()
        relaySources = []
        relayHistories = [:]
        // Known to be empty now, so the saved cache's readings don't stand in for it.
        relayReadOnce = true
        let now = Date.now
        cloudReadAt = now
        relaySnapshot = .init(checkedAt: now, sources: [])
        publishPolicy.reset()
        lastHistoryHour = nil
        ownRecord = nil
        subscriptionsCurrent = false
        preferencesBase = nil
        defaults.set(false, forKey: Keys.published)
        defaults.set(false, forKey: Keys.alertPreferencesShared)
        rebuild()
        // The zone's subscriptions went with it; without new ones, pushes and alerts stop.
        await prepareNotifications()
    }

    /// A background app refresh: the next one is asked for first, so it's on the calendar even
    /// if this one runs out of time, then the relay and this iPhone's keys.
    func backgroundRefresh() async {
        await scheduleBackgroundRefresh()
        await refresh(force: true)
        // After it ran: a run the system cut short isn't recorded as one that went well.
        SyncHealthLog.record(.backgroundRefresh, Task.isCancelled ? .timedOut : .ok, in: defaults)
    }

    /// A silent push: a Mac sent new readings. Returns whether what this iPhone shows changed.
    func refreshForPush() async -> Bool {
        let before = changesGivenOut
        if liveRequestedAt != nil, !isWaitingForRelay(.now), let read = relayAccess?.sources {
            let ids = liveMacs.map { $0.id }
            if !ids.isEmpty {
                let generation = relayGeneration
                do {
                    let result = try await Self.iCloud { try await read(ids) }
                    if relayGeneration == generation { adoptLive(result, now: .now) }
                } catch {
                    if relayGeneration == generation { noteLiveFailure(error, now: .now) }
                }
                return changesGivenOut != before
            }
        }
        // Keys on this iPhone can wait for a full refresh.
        await refresh(force: true, includeKeys: false)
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

    /// Subscribes to source changes (silent) and the alert kinds turned on (visible
    /// notifications); called again whenever the alert choices change.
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
                    // Choices changed while this request was away: write the latest choices
                    // next, rather than letting an older request win the notification filter.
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

    // MARK: Keys and budgets

    func metadata(for provider: Provider) async -> APIKeyStore.Metadata? {
        let keys = self.keys
        return await BlockingIO.run { keys.metadata(for: provider) }
    }

    /// - Parameter now: a fixed clock (tests), which the refresh that follows runs on too.
    func saveKey(_ key: String, for provider: Provider, region: String?, warning: String? = nil, now: Date? = nil) async throws {
        let keys = self.keys
        try await BlockingIO.run { try keys.save(key, for: provider, region: region, warning: warning, now: now ?? .now) }
        keyDiscovery.invalidate()
        keyedProviders = Provider.allCases.filter { $0 == provider || keyedProviders.contains($0) }
        defaults.set(keyedProviders.map(\.rawValue), forKey: Keys.keyedProviders)
        // Checked now: the old key's spacing and any 429 wait don't apply to a new one.
        keyGate.reset(provider)
        rateLimitedUntil[provider] = nil
        publishPolicy.reset()
        hasOnboarded = true
        if sampleMode {
            sampleMode = false
        }
        await refresh(force: true, now: now)
    }

    /// - Parameter now: a fixed clock (tests), which the refresh that follows runs on too.
    func removeKey(for provider: Provider, now: Date? = nil) async throws {
        let keys = self.keys
        try await BlockingIO.run { try keys.remove(for: provider) }
        keyDiscovery.invalidate()
        localStatuses[provider] = nil
        localCheckedAt[provider] = nil
        localFailedAt[provider] = nil
        keyGate.reset(provider)
        rateLimitedUntil[provider] = nil
        // Gone from iCloud on this refresh, not a minute later, so no launch brings it back.
        keyedProviders.removeAll { $0 == provider }
        defaults.set(keyedProviders.map(\.rawValue), forKey: Keys.keyedProviders)
        publishPolicy.reset()
        await refresh(force: true, now: now)
    }

    // MARK: Plan sessions

    func sessionMetadata(for provider: Provider) async -> PhoneSessionMetadata? {
        guard let sessions else { return nil }
        let owner = PhoneSignIn.sessionOwner(for: provider)
        return await BlockingIO.run { sessions.metadata(for: owner) }
    }

    /// Keeps a session from a sign-in on this iPhone, for the provider and every plan sharing it
    /// (a Cursor sign-in reads Grok Bot too), and starts reading them. Returns once it's in the
    /// Keychain, so the sign-in sheet doesn't wait for a refresh that's queued behind another.
    /// - Parameter now: a fixed clock (tests), which the refresh that follows runs on too.
    func saveSession(_ session: PhoneSession, for provider: Provider, now: Date? = nil) async throws {
        guard let refresher, PhoneConnect.productionAllowlist.contains(provider) else { throw PhoneSessionStore.SessionError.encoding }
        let owner = PhoneSignIn.sessionOwner(for: provider)
        try await refresher.replace(owner, with: session, now: now ?? .now)
        sessionDiscovery.invalidate()
        let covered = PhoneSignIn.sharingSession(with: provider)
        setSessionProviders(PhoneSignIn.providers.filter { covered.contains($0) || sessionProviders.contains($0) })
        refusedSessions.remove(owner)
        notOnPlan = notOnPlan.filter { !covered.contains($0.key) }
        for plan in covered {
            localStatuses[plan] = nil
            localFailedAt[plan] = nil
            keyGate.reset(plan)
            rateLimitedUntil[plan] = nil
        }
        publishPolicy.reset()
        hasOnboarded = true
        if sampleMode {
            sampleMode = false
        }
        Task { await refresh(force: true, now: now) }
    }

    /// Signs this iPhone out of a plan, and every plan sharing its session: the session is
    /// deleted after any renewal under way, so that renewal can't bring it back.
    /// - Parameter now: a fixed clock (tests), which the refresh that follows runs on too.
    func removeSession(for provider: Provider, now: Date? = nil) async throws {
        guard let refresher else { return }
        let owner = PhoneSignIn.sessionOwner(for: provider)
        try await refresher.replace(owner, with: nil)
        sessionDiscovery.invalidate()
        let covered = PhoneSignIn.sharingSession(with: provider)
        for plan in covered {
            localStatuses[plan] = nil
            localCheckedAt[plan] = nil
            localFailedAt[plan] = nil
            keyGate.reset(plan)
            rateLimitedUntil[plan] = nil
        }
        refusedSessions.remove(owner)
        notOnPlan = notOnPlan.filter { !covered.contains($0.key) }
        // Gone from iCloud on this refresh, as a removed key is.
        setSessionProviders(sessionProviders.filter { !covered.contains($0) })
        publishPolicy.reset()
        await refresh(force: true, now: now)
    }

    /// The selected Moonshot account takes precedence over a retained reading from another
    /// region. Callers pass the editor's choice; no credential read is needed for this label.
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
        // Applied to the reading there is, at once: Anthropic's report may not be due for a
        // quarter of an hour.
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
