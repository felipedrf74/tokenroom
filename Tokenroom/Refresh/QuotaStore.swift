import AppKit
import CloudKit
import Foundation
import Observation
import os

@Observable
@MainActor
final class QuotaStore {
    var statuses: [Provider: ProviderStatus] = [:] { didSet { schedulePresentationClock() } }
    var checkedAt: [Provider: Date] = [:] { didSet { schedulePresentationClock() } }
    private(set) var presentationNow = Date.now
    var lastAttempt: Date?
    private(set) var nextTimedCheck: Date?
    var isRefreshing = false
    private(set) var checkingSince: [Provider: Date] = [:]
    var settings: AppSettings
    var showsLegacyNotice: Bool
    var pendingKeyProvider: Provider?
    let signIn: SignInCoordinator
    let relay: RelayPublisher?
    let history: HistoryStore
    @ObservationIgnored private var loadedNews: NewsStore?
    private let newsDefaults: UserDefaults?
    private let newsLaunchDate: Date
    var news: NewsStore? { resolveNews() }
    private var alertLedger: AlertLedger

    private let clients: [Provider: any ProviderClient]
    private let cache: SnapshotCache
    private var retryWaits: [Provider: RetryWait] = [:]
    private let waitLogins: [Provider: @Sendable () -> String?]
    @ObservationIgnored var retryClock: () -> Date = { .now }
    private var lastAttemptAt: [Provider: Date] = [:]
    @ObservationIgnored private var savedKeyValidations: [Provider: SavedKeyValidation] = [:]
    @ObservationIgnored private var readingRevisions: [Provider: APIKeyClient.Revision] = [:]
    private var rawSnapshots: [Provider: QuotaSnapshot] = [:]
    private var loopTask: Task<Void, Never>?
    private var presentationTask: Task<Void, Never>?
    private var powerObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var useMonitor: Any?
    private var timeZoneTask: Task<Void, Never>?
    @ObservationIgnored var currentTimeZone: () -> TimeZone = {
        NSTimeZone.resetSystemTimeZone()
        return .current
    }
    private typealias Check = Task<Void, Never>
    private struct Job {
        var validation: SavedKeyValidation?
        let id: UUID
        let task: Check
        var localOnly = false
    }

    private struct AutomaticCheck {
        let started: Date
        let wasResting: Bool
    }

    @ObservationIgnored private var running: [Provider: Job] = [:]
    @ObservationIgnored private var queued: [Provider: Job] = [:]
    @ObservationIgnored private var automaticChecks: [Provider: AutomaticCheck] = [:]
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private(set) var sharing: Task<Void, Never>?
    private var deferredSharing: Task<Void, Never>?
    @ObservationIgnored private var sharingDue: Date?
    @ObservationIgnored private var unsavedSince: Date?
    nonisolated static let longestUnsaved: TimeInterval = 5 * 60
    private(set) var maintenance: Task<Void, Never>?
    private var maintenanceID: UUID?
    @ObservationIgnored var sharingClock: () -> Date = { .now }
    @ObservationIgnored var waitBeforeSharing: @Sendable (TimeInterval) async throws -> Void = { try await TimeLimit.pause($0) }
    @ObservationIgnored var waitToAge: @Sendable (TimeInterval) async throws -> Void = { try await TimeLimit.pause($0) }
    private var liveNews: Task<Void, Never>?
    private var newsLoop: Task<Void, Never>?
    @ObservationIgnored var checkClock: () -> Date = { .now }
    @ObservationIgnored var waitForNextCheck: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
    }
    @ObservationIgnored var waitForNextNewsCheck: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }
    private(set) var offlineRetry: Task<Void, Never>?
    nonisolated static let offlineRetryDelay: TimeInterval = 45
    var waitBeforeOfflineRetry: @Sendable () async -> Void = {
        try? await Task.sleep(nanoseconds: UInt64(QuotaStore.offlineRetryDelay * 1_000_000_000))
    }
    nonisolated static let networkSettles: TimeInterval = 2
    nonisolated static let recoverySpacing: TimeInterval = 15
    @ObservationIgnored var waitBeforeRecovery: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }
    @ObservationIgnored var recoveryClock: () -> Date = { .now }
    nonisolated static let provesAwake: TimeInterval = 2 * 60
    @ObservationIgnored var waitToProveAwake: @Sendable (TimeInterval) async throws -> Void = { try await TimeLimit.pause($0) }
    @ObservationIgnored var timeAsleep: () -> TimeInterval = {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 - TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
    }
    @ObservationIgnored private var awakeWatch: Task<Void, Never>?
    @ObservationIgnored private var networkWatcher: NetworkWatcher?
    @ObservationIgnored private var connectivity = Connectivity()
    @ObservationIgnored private(set) var recovery: Task<Void, Never>?
    private var shareAgain = false
    @ObservationIgnored private var hasChecked = false
    private(set) var responder = LiveResponder()
    @ObservationIgnored private var liveChecks: [String: String] = [:]
    @ObservationIgnored private var liveViewers: [String: Date] = [:]
    private var demandWatch: Task<Void, Never>?
    private var accountWatch: Task<Void, Never>?
    private var liveRound: Task<Void, Never>?
    private var liveRoundID: UUID?
    private var activityWatcher: UsageActivityWatcher?
    private var activityRoutes: [UsageActivityWatcher.Route] = []
    private var pendingActivity: Set<Provider> = []
    private var activityTasks: [Provider: Task<Void, Never>] = [:]
    private var activityNaps: [Provider: Task<Void, any Error>] = [:]
    private var codexChangedFiles: Set<URL> = []
    private var codexBaselineAccount: String?
    @ObservationIgnored var codexAccount: @Sendable () -> String? = { nil }
    @ObservationIgnored var activityDelay: TimeInterval = 1
    @ObservationIgnored var activityFloor: TimeInterval = 30
    @ObservationIgnored var codexReconcile: TimeInterval = 5 * 60
    @ObservationIgnored var activityWatchLatency: CFTimeInterval = 0.3
    @ObservationIgnored var activityClock: () -> Date = { .now }
    @ObservationIgnored var activitySleep: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }
    @ObservationIgnored private let codexSessionCache = CodexSessionCache()
    @ObservationIgnored var codexSessions: URL = CredentialReaders.codexHome.appendingPathComponent("sessions", isDirectory: true)
    private var liveActivity: NSObjectProtocol?
    @ObservationIgnored var demandClock: () -> Date = { .now }
    @ObservationIgnored var waitForDemandPoll: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }
    private var snapshotsDirty = false
    private let logger = Logger(subsystem: TokenroomIdentity.bundleID, category: "refresh")

    init(
        settings: AppSettings = AppSettings(),
        clients: [any ProviderClient] = QuotaStore.defaultClients,
        cache: SnapshotCache = SnapshotCache(),
        signIn: SignInCoordinator = SignInCoordinator(),
        relay: RelayPublisher? = nil,
        news: NewsStore? = nil,
        newsDefaults: UserDefaults? = nil,
        waitLogins: [Provider: @Sendable () -> String?] = [:],
        showsLegacyNotice: Bool = false
    ) {
        self.settings = settings
        self.clients = Dictionary(uniqueKeysWithValues: clients.map { ($0.provider, $0) })
        self.cache = cache
        self.relay = relay
        self.loadedNews = news
        self.newsDefaults = newsDefaults
        let launchTime = Date.now.timeIntervalSince1970
        self.newsLaunchDate = Date(timeIntervalSince1970: launchTime)
        if let newsDefaults, news == nil {
            let seen = newsDefaults.object(forKey: NewsStore.Keys.seenAt) as? Double
            if (seen ?? .infinity) > launchTime {
                _ = NewsRuntime.liveNewsStore(defaults: newsDefaults, directory: nil, now: newsLaunchDate)
            }
        }
        self.waitLogins = waitLogins
        self.history = HistoryStore(directory: cache.directory)
        self.alertLedger = AlertLedger.load(from: cache.directory)
        self.showsLegacyNotice = showsLegacyNotice
        self.signIn = signIn
        let cached = cache.load()
        checkedAt = cache.loadChecked()
        for provider in Provider.allCases {
            if let snapshot = cached[provider] {
                rawSnapshots[provider] = snapshot.applyingBudget(reference: nil)
                statuses[provider] = .stale(snapshot.applyingBudget(reference: settings.budgetReference(for: provider)))
                if provider == .claude, let client = self.clients[provider] as? ClaudeClient {
                    client.state.restoreBridge(from: snapshot)
                }
            } else {
                statuses[provider] = .loading
            }
        }
        for (provider, wait) in settings.providerWaits.holding(at: .now, login: { waitLogins[$0]?() }) {
            guard self.clients[provider] != nil else { continue }
            retryWaits[provider] = wait
            statuses[provider] = .rateLimited(until: wait.until, cached: statuses[provider]?.snapshot)
        }
        signIn.statusForProvider = { [weak self] provider in self?.statuses[provider] }
        signIn.onConnected = { [weak self] provider in
            guard let self else { return }
            self.settings.setEnabled(provider, true)
            Task { await self.credentialsChanged(for: provider) }
        }
        relay?.onTurnedOn = { [weak self] in
            guard let self else { return }
            self.macIsInUse()
            if self.hasChecked { Task { await self.share() } }
        }
        bindNewsPermission()
    }

    func startChecking() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            await self?.refresh(force: true)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "TokenroomSendTestAlert") {
                await self?.relay?.sendTestAlert()
            }
            #endif
            await self?.checkOnTimer()
        }
    }

    func start() {
        guard loopTask == nil else { return }
        startChecking()
        schedulePresentationClock()
        startNewsLoop()
        startDemandWatch()
        startActivityWatch()
        let watcher = NetworkWatcher()
        watcher.start { [weak self] in self?.networkReturned() }
        networkWatcher = watcher
        let center = NSWorkspace.shared.notificationCenter
        powerObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.willSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.macWoke() }
            },
        ] + [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.macIsInUse() }
            }
        }
        useMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            self?.macIsInUse()
            return event
        }
        timeZoneTask = Task { [weak self] in
            let notifications = NotificationCenter.default.notifications(named: .NSSystemTimeZoneDidChange)
            for await _ in notifications {
                NSTimeZone.resetSystemTimeZone()
                self?.ageReadings(at: .now)
            }
        }
    }

    private func checkOnTimer() async {
        while !Task.isCancelled {
            let interval = max(settings.refreshInterval, 60)
            nextTimedCheck = checkClock().addingTimeInterval(interval)
            let wait = waitForNextCheck
            try? await wait(interval)
            if Task.isCancelled { return }
            await refresh()
        }
    }

    func setRefreshMinutes(_ minutes: Int) {
        guard settings.refreshMinutes != minutes else { return }
        settings.refreshMinutes = minutes
        macIsInUse()
        guard loopTask != nil else { return }
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            await self?.checkOnTimer()
        }
    }

    func macWoke() {
        didWake()
        Task { await refreshIfStale() }
    }

    func macIsInUse() {
        if connectivity.isAsleep { macWoke() }
    }

    private func endSleep() -> Bool {
        guard connectivity.isAsleep else { return false }
        didWake()
        return true
    }

    func refreshNow(_ providers: [Provider]? = nil) async {
        await refresh(force: true, providers: endSleep() ? nil : providers)
    }

    private func watchForAnUnannouncedWake() {
        awakeWatch?.cancel()
        let wait = waitToProveAwake
        awakeWatch = Task { [weak self] in
            while let slept = self?.timeAsleep() {
                do { try await wait(Self.provesAwake) } catch { return }
                guard !Task.isCancelled, let self else { return }
                if self.timeAsleep() - slept < 1 { return self.macIsInUse() }
            }
        }
    }

    func didWake() {
        awakeWatch?.cancel()
        awakeWatch = nil
        connectivity.woke(at: recoveryClock())
        relay?.didWake()
        startNewsLoop()
        startDemandWatch()
        schedulePresentationClock()
        guard deferredSharing != nil else { return }
        deferredSharing?.cancel()
        deferredSharing = nil
        scheduleSharing()
    }

    func willSleep() {
        if unsavedSince != nil { saveReadings() }
        cancelChecks()
        sharing?.cancel()
        deferredSharing?.cancel()
        deferredSharing = nil
        maintenance?.cancel()
        maintenance = nil
        stopRecovering()
        connectivity.fellAsleep()
        newsLoop?.cancel()
        newsLoop = nil
        loadedNews?.cancelPass()
        stopDemandWatch()
        watchForAnUnannouncedWake()
    }

    func startDemandWatch() {
        guard let relay, relay.isAvailable else { return }
        relay.onLookable = { [weak self] in self?.resumeDemandWatch() }
        if demandWatch == nil { demandWatch = Task { [weak self] in await self?.watchDemand() } }
        guard accountWatch == nil else { return }
        accountWatch = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged) {
                self?.accountChanged()
            }
        }
    }

    private func resumeDemandWatch() {
        guard accountWatch != nil, demandWatch == nil, !connectivity.isAsleep else { return }
        demandWatch = Task { [weak self] in await self?.watchDemand(firstWait: LiveResponder.restingRetry) }
    }

    func accountChanged() {
        liveChecks.removeAll()
        liveViewers.removeAll()
        responder.reset()
        relay?.accountChanged()
        liveRound?.cancel()
        liveRound = nil
        holdLiveActivity(false)
        if hasChecked { Task { await share() } }
    }

    private func stopDemandWatch() {
        demandWatch?.cancel()
        demandWatch = nil
        liveRound?.cancel()
        liveRound = nil
        liveChecks.removeAll()
        liveViewers.removeAll()
        responder.reset()
        holdLiveActivity(false)
    }

    private func watchDemand(firstWait: TimeInterval? = nil) async {
        var firstWait = firstWait
        var missedAfter: TimeInterval?
        while !Task.isCancelled {
            if relay?.canLook != true, !responder.isLive(at: demandClock()) {
                holdLiveActivity(false)
                demandWatch = nil
                return
            }
            let wait = firstWait ?? responder.pollInterval(at: demandClock(), asked: relay?.demandAsked ?? true, missedAfter: missedAfter)
            firstWait = nil
            do {
                try await waitForDemandPoll(wait)
            } catch {
                return
            }
            guard !Task.isCancelled, let relay else { return }
            guard let demand = await relay.liveDemand(now: demandClock()), !Task.isCancelled else {
                missedAfter = wait
                if !Task.isCancelled { holdLiveActivity(responder.isLive(at: demandClock())) }
                continue
            }
            missedAfter = nil
            answer(responder.observe(demand, now: demandClock()))
        }
    }

    func answer(_ decision: LiveResponder.Decision) {
        let live = responder.isLive(at: demandClock())
        if responder.served != liveViewers {
            liveChecks.removeAll()
            liveViewers = responder.served
        }
        holdLiveActivity(live)
        guard case .answer(let floor) = decision else {
            if live { scheduleSharing() }
            return
        }
        let due = liveDueProviders(floor: floor, now: Date())
        scheduleSharing()
        guard !due.isEmpty, liveRound == nil else { return }
        let round = UUID()
        liveRoundID = round
        liveRound = Task { [weak self] in
            await self?.refresh(force: true, providers: due)
            guard let self, self.liveRoundID == round else { return }
            self.liveRound = nil
        }
    }

    private func holdLiveActivity(_ live: Bool) {
        if live, liveActivity == nil {
            liveActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Answering a live view on iPhone")
        } else if !live, let activity = liveActivity {
            ProcessInfo.processInfo.endActivity(activity)
            liveActivity = nil
        }
    }

    private func bindNewsPermission() {
        loadedNews?.allowsRefresh = { [weak self] in self?.settings.newsEnabled == true }
    }

    private func resolveNews(initialCache: NewsCache? = nil) -> NewsStore? {
        guard loadedNews == nil, let newsDefaults else { return loadedNews }
        loadedNews = NewsRuntime.liveNewsStore(defaults: newsDefaults, directory: cache.directory, now: newsLaunchDate, initialCache: initialCache)
        bindNewsPermission()
        return loadedNews
    }

    func startNewsLoop() {
        guard newsLoop == nil, loadedNews != nil || newsDefaults != nil else { return }
        newsLoop = Task { [weak self] in await self?.runNewsLoop() }
    }

    private func runNewsLoop() async {
        while !Task.isCancelled {
            if settings.newsEnabled, loadedNews == nil {
                let directory = cache.directory
                let saved = await BlockingIO.run { NewsCache.load(from: directory) }
                guard !Task.isCancelled else { return }
                _ = resolveNews(initialCache: saved)
            }
            if settings.newsEnabled, let news = loadedNews {
                await news.refresh(preferences: settings.alertPreferences, notifies: settings.showsAlertsOnMac,
                                   waitsForFollowUp: true, cancellable: true)
            }
            let now = Date()
            let next = if settings.newsEnabled, let news = loadedNews {
                NewsCadence.nextCheck(cache: news.cache, sources: news.sources, now: now)
            } else {
                now.addingTimeInterval(NewsCadence.longestWait)
            }
            do {
                try await waitForNextNewsCheck(max(0, next.timeIntervalSince(now)))
            } catch {
                return
            }
        }
    }

    func stop() {
        if unsavedSince != nil { saveReadings() }
        presentationTask?.cancel()
        presentationTask = nil
        loopTask?.cancel()
        loopTask = nil
        nextTimedCheck = nil
        powerObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        powerObservers = []
        useMonitor.map(NSEvent.removeMonitor)
        useMonitor = nil
        awakeWatch?.cancel()
        awakeWatch = nil
        timeZoneTask?.cancel()
        timeZoneTask = nil
        cancelChecks()
        sharing?.cancel()
        sharing = nil
        deferredSharing?.cancel()
        deferredSharing = nil
        maintenance?.cancel()
        maintenance = nil
        stopRecovering()
        connectivity = Connectivity()
        networkWatcher?.stop()
        networkWatcher = nil
        newsLoop?.cancel()
        newsLoop = nil
        stopDemandWatch()
        accountWatch?.cancel()
        accountWatch = nil
        activityWatcher?.stop()
        activityWatcher = nil
        activityTasks.values.forEach { $0.cancel() }
        activityTasks = [:]
        pendingActivity = []
        signIn.cancel()
    }

    static var activityRoutes: [UsageActivityWatcher.Route] {
        [
            .init(folder: ClaudeStatusLineBridge.standard.bridgeDirectory, provider: .claude),
            .init(folder: CredentialReaders.codexHome.appendingPathComponent("sessions", isDirectory: true), provider: .openai),
        ]
    }

    func startActivityWatch(routes: [UsageActivityWatcher.Route] = QuotaStore.activityRoutes) {
        guard activityWatcher == nil else { return }
        activityRoutes = routes
        let watcher = UsageActivityWatcher(routes: routes, latency: activityWatchLatency) { [weak self] providers, paths in
            Task { @MainActor in self?.noteActivity(providers, paths: paths) }
        }
        watcher.start()
        activityWatcher = watcher
    }

    func refreshActivityWatch() {
        guard let current = activityWatcher else { return }
        let next = UsageActivityWatcher(routes: activityRoutes, latency: activityWatchLatency) { [weak self] providers, paths in
            Task { @MainActor in self?.noteActivity(providers, paths: paths) }
        }
        guard next.watched != current.watched else { return }
        current.stop()
        next.start()
        activityWatcher = next
    }

    func noteActivity(_ providers: Set<Provider>, paths: [String] = []) {
        if providers.contains(where: { settings.isEnabled($0) }) { relay?.noteActivity() }
        codexChangedFiles.formUnion(paths.filter { $0.hasSuffix(".jsonl") }.map { URL(fileURLWithPath: $0) })
        for provider in providers where settings.isEnabled(provider) {
            pendingActivity.insert(provider)
            activityNaps[provider]?.cancel()
            guard activityTasks[provider] == nil else { continue }
            activityTasks[provider] = Task { @MainActor [weak self] in
                await self?.runActivity(for: provider)
                self?.activityTasks[provider] = nil
            }
        }
    }

    private func runActivity(for provider: Provider) async {
        while !Task.isCancelled, pendingActivity.contains(provider) {
            let sleep = activitySleep
            do { try await sleep(activityDelay) } catch { return }
            pendingActivity.remove(provider)
            var files: Set<URL> = []
            if provider == .openai {
                files = codexChangedFiles
                codexChangedFiles = []
            }
            if provider == .openai, let session = await applyCodexSession(files) {
                if activityWait(provider, floor: codexReconcile) <= 0 {
                    await refresh(force: true, providers: [provider])
                } else if session == .applied {
                    await share()
                }
                continue
            }
            if await applyRestingReading(provider) { continue }
            let wait = activityWait(provider, floor: activityFloor)
            if wait > 0 {
                pendingActivity.insert(provider)
                codexChangedFiles.formUnion(files)
                let nap = Task { try await sleep(wait) }
                activityNaps[provider] = nap
                _ = try? await nap.value
                activityNaps[provider] = nil
                if Task.isCancelled { return }
                continue
            }
            await refresh(force: true, providers: [provider])
        }
    }

    func retryAvailableAt(for provider: Provider, at date: Date? = nil) -> Date? {
        let now = date ?? retryClock()
        var until = retryWaits[provider]?.end(at: now) ?? .distantPast
        if let attempt = lastAttemptAt[provider], attempt <= now {
            until = max(until, attempt.addingTimeInterval(provider.minimumInterval))
        }
        return until > now ? until : nil
    }

    private func readingBetweenCalls(_ provider: Provider, client: any ProviderClient) async -> QuotaSnapshot? {
        var previous = statuses[provider]?.snapshot
        if let kept = previous?.fetchedAt, let checked = checkedAt[provider], checked > kept {
            previous?.fetchedAt = checked
        }
        let baseline = previous
        return await TimeLimit.run(client.fetchBudget, otherwise: nil) {
            await client.fetchBetweenCalls(previous: baseline)
        }
    }

    private func applyRestingReading(_ provider: Provider) async -> Bool {
        guard running[provider] == nil, let client = clients[provider], retryAvailableAt(for: provider) != nil else { return false }
        let generation = refreshGeneration
        let viewers = liveViewers
        let attempt = lastAttemptAt[provider]
        let retry = retryWaits[provider]
        let reading = await readingBetweenCalls(provider, client: client)
        guard !Task.isCancelled, generation == refreshGeneration, settings.isEnabled(provider) else { return true }
        guard running[provider] == nil, lastAttemptAt[provider] == attempt, retryWaits[provider] == retry else { return false }
        guard let reading else { return true }
        let previous = rawSnapshots[provider], shown = shownFreshness(provider)
        if viewers == liveViewers { recordCheck(provider, result: .success(reading)) }
        apply(provider: provider, result: .success(reading))
        retryWaits[provider] = retry
        if Self.sameUsage(previous, reading), shown == shownFreshness(provider), settleQuietly() { return true }
        saveReadings()
        await share()
        return true
    }

    private struct ShownFreshness: Equatable {
        let state: String
        let oldWindows: Set<String>
    }

    private func shownFreshness(_ provider: Provider) -> ShownFreshness {
        let now = Date.now, status = presentationStatus(for: provider, at: now)
        let old = status.snapshot?.windows.filter { window in
            let at = window.observedAt ?? lastChecked(provider)
            return at.map { ReadingFreshness.isStale($0, now: now) || ReadingFreshness.isFuture($0, now: now) } ?? false
        }
        return ShownFreshness(state: status.relayState, oldWindows: Set(old?.map(\.id) ?? []))
    }

    private func settleQuietly() -> Bool {
        let now = sharingClock()
        let envelope = relayEnvelope(at: now)
        guard relay?.isHistoryDue(now: now) != true, !hasDueAlerts(for: envelope.usageProviders, now: now) else { return false }
        if unsavedSince == nil { unsavedSince = .now }
        scheduleSharing(envelope, now: now)
        return true
    }

    private func hasDueAlerts(for providers: [RelayProvider], now: Date) -> Bool {
        var ledger = alertLedger
        ledger.process(providers, preferences: settings.alertPreferences, now: now)
        let due = ledger.due(preferences: settings.alertPreferences, now: now)
        guard !due.isEmpty, sendsAlertsToiCloud, relay?.canSend(now: now) != true else { return !due.isEmpty }
        return !ledger.settle(due, delivery: .init(), showsHere: settings.showsAlertsOnMac, now: now).isEmpty
    }

    private func saveReadings() {
        unsavedSince = nil
        persistLiveSnapshots()
        cache.saveChecked(checkedAt)
        history.saveIfNeeded()
    }

    private func activityWait(_ provider: Provider, floor: TimeInterval) -> TimeInterval {
        guard provider.minimumInterval == 0, let last = lastAttemptAt[provider] else { return 0 }
        let since = activityClock().timeIntervalSince(last)
        return since < 0 ? 0 : max(0, floor - since)
    }

    enum CodexSession { case applied, alive }

    private func applyCodexSession(_ changed: Set<URL>) async -> CodexSession? {
        let generation = refreshGeneration
        let sessions = codexSessions
        let sessionCache = codexSessionCache
        let currentAccount = codexAccount
        let account = await BlockingIO.run { currentAccount() }
        guard let account, codexBaselineAccount == account else { return nil }
        let files = Array(changed)
        guard let reading = await BlockingIO.run({ CodexSessionReader.reading(in: sessions, changed: files, account: account, cache: sessionCache) }) else { return nil }
        guard !Task.isCancelled, generation == refreshGeneration, codexBaselineAccount == account else { return .alive }
        guard let snapshot = reading.merged(into: rawSnapshots[.openai]) else {
            return reading.alreadyApplied(to: rawSnapshots[.openai]) ? .alive : nil
        }
        let previous = rawSnapshots[.openai], shown = shownFreshness(.openai)
        let until = retryWaits[.openai]
        recordCheck(.openai, result: .success(snapshot))
        apply(provider: .openai, result: .success(snapshot))
        retryWaits[.openai] = until
        if reading.alreadyApplied(to: snapshot), Self.sameUsage(previous, snapshot), shown == shownFreshness(.openai), settleQuietly() { return .alive }
        saveReadings()
        if !reading.alreadyApplied(to: snapshot) {
            if activityWait(.openai, floor: activityFloor) > 0 { await share() }
            return nil
        }
        return .applied
    }

    private func schedulePresentationClock() {
        guard loopTask != nil else { return }
        presentationTask?.cancel()
        presentationTask = Task { [weak self] in
            while !Task.isCancelled {
                let now = Date.now
                guard let self else { return }
                let due = resetProviders(after: presentationNow, through: now)
                ageReadings(at: now)
                if !due.isEmpty {
                    await refresh(force: true, providers: due)
                }
                let next = nextPresentationDate(after: now)
                let wait = waitToAge
                try? await wait(max(0.001, next.timeIntervalSince(now)))
            }
        }
    }

    func resetProviders(after previous: Date, through now: Date) -> [Provider] {
        popoverProviders.filter { provider in
            resetCheckDates(for: provider).contains { $0 > previous && $0 <= now }
        }
    }

    private func resetCheckDates(for provider: Provider) -> [Date] {
        guard let status = statuses[provider], let snapshot = status.snapshot else { return [] }
        let last = lastAttemptAt[provider] ?? .distantPast
        let retry: Date
        switch status {
        case .live: retry = retryWaits[provider]?.end(at: retryClock()) ?? .distantPast
        case .rateLimited(let until, _): retry = until
        default: return []
        }
        let permitted = max(last.addingTimeInterval(provider.minimumInterval), retry)
        return snapshot.windows.compactMap { window in
            guard let reset = window.resetsAt, reset > last || retry > last,
                  !showsGrokExtra(provider) || window.id == "on-demand" else { return nil }
            return max(reset, permitted)
        }
    }

    func ageReadings(at date: Date) {
        presentationNow = date
        if let unsavedSince, !(0..<Self.longestUnsaved).contains(date.timeIntervalSince(unsavedSince)) { saveReadings() }
    }

    func nextPresentationDate(after date: Date) -> Date {
        let boundaries = statuses.flatMap { provider, status -> [Date] in
            if case .unreachable(nil) = status, let retry = retryAvailableAt(for: provider, at: date) {
                return [retry]
            }
            guard let snapshot = status.snapshot else { return [] }
            let checked = lastChecked(provider) ?? snapshot.fetchedAt
            let observations = snapshot.windows.compactMap { $0.observedAt?.addingTimeInterval(ReadingFreshness.staleAfter + ReadingFreshness.boundaryStep) }
            return snapshot.windows.compactMap(\.resetsAt) + observations + [checked.addingTimeInterval(ReadingFreshness.staleAfter + ReadingFreshness.boundaryStep)]
        }
        let reads = popoverProviders.flatMap { resetCheckDates(for: $0) }
        return (boundaries + reads).filter { $0 > date }.min().map { min($0, date.addingTimeInterval(60)) }
            ?? date.addingTimeInterval(60)
    }

    func presentationStatus(for provider: Provider, at date: Date? = nil) -> ProviderStatus {
        let raw = statuses[provider] ?? .loading
        let status = showsGrokExtra(provider) ? raw.showingGrokExtra : raw
        if case .live(let snapshot) = status,
           ReadingFreshness.isStale(lastChecked(provider) ?? snapshot.fetchedAt, now: date ?? presentationNow) {
            return .stale(snapshot)
        }
        return status
    }

    func refreshIfStale(after seconds: TimeInterval = 45) async {
        _ = endSleep()
        await refresh(force: true, staleAfter: seconds)
    }

    private func cancelChecks() {
        refreshGeneration &+= 1
        for job in running.values { job.task.cancel() }
        for job in queued.values { job.task.cancel() }
        queued.removeAll()
        automaticChecks.removeAll()
        lastAttempt = nil
    }

    func refresh(force: Bool = false, providers: [Provider]? = nil, staleAfter: TimeInterval? = nil) async {
        guard !connectivity.isAsleep else { return }
        let generation = refreshGeneration
        let now = checkClock()
        let eligible = Set(providers ?? Provider.allCases).filter { settings.isEnabled($0) && clients[$0] != nil }
        var requested = eligible
        let timer = !force && providers == nil
        let timerSpacing: TimeInterval = 15
        if timer, eligible.isEmpty {
            if let lastAttempt, (0..<timerSpacing).contains(now.timeIntervalSince(lastAttempt)) { return }
        } else if let interval = staleAfter ?? (timer ? timerSpacing : nil) {
            requested = eligible.filter { provider in
                guard let check = automaticChecks[provider] else { return true }
                if check.wasResting && retryAvailableAt(for: provider) == nil { return true }
                return !(0..<interval).contains(now.timeIntervalSince(check.started))
            }
            guard !requested.isEmpty else {
                guard timer else { return }
                let existing = eligible.compactMap { running[$0]?.task }
                for task in existing { await task.value }
                return
            }
        }
        if providers == nil, requested.count == eligible.count { lastAttempt = now }
        let tasks = requested.map { scheduleCheck($0, force: force && staleAfter == nil, targeted: providers != nil) }
        for task in tasks {
            await task.value
            guard generation == refreshGeneration else { return }
        }
        hasChecked = true
        saveReadings()
        if providers == nil { refreshActivityWatch() }
        if force {
            await share()
        } else {
            Task { [weak self] in
                guard let self, generation == self.refreshGeneration else { return }
                await self.share()
            }
        }
    }

    func credentialsChanged(for provider: Provider, validation: SavedKeyValidation? = nil) async {
        let wasAsleep = endSleep()
        while let check = running[provider]?.task { await check.value }
        liveChecks[provider.rawValue] = nil
        if provider == .openai { codexBaselineAccount = nil }
        lastAttemptAt[provider] = nil
        retryWaits[provider] = nil
        clients[provider]?.credentialsChanged()
        rememberWait(for: provider)
        if settings.isEnabled(provider), !connectivity.isAsleep, clients[provider] is APIKeyClient {
            savedKeyValidations[provider] = validation
        }
        await refresh(force: true, providers: wasAsleep ? nil : [provider])
    }

    @discardableResult
    func setEnabled(_ provider: Provider, _ isOn: Bool) -> Task<Void, Never>? {
        guard settings.isEnabled(provider) != isOn else { return nil }
        if !isOn && signIn.isWorking(provider) {
            signIn.cancel()
        }
        settings.setEnabled(provider, isOn)
        let wasAsleep = endSleep()
        return Task {
            if isOn || wasAsleep {
                await refresh(force: true, providers: wasAsleep ? nil : [provider])
            }
            relay?.providersChanged()
            await share()
        }
    }

    private func scheduleCheck(_ provider: Provider, force: Bool, targeted: Bool) -> Check {
        let prior = running[provider]
        if let prior {
            if let next = queued[provider] { return next.task }
            if !force, !prior.task.isCancelled, !prior.localOnly || retryAvailableAt(for: provider) != nil {
                return prior.task
            }
        }
        let id = UUID()
        let task = Check { @MainActor [weak self] in
            if let prior { await prior.task.value }
            guard let self, self.running[provider]?.id == id else { return }
            await self.collect(provider, targeted: targeted)
            self.running[provider] = self.queued.removeValue(forKey: provider)
            if self.running.isEmpty { self.isRefreshing = false }
        }
        if prior == nil {
            running[provider] = Job(validation: savedKeyValidations.removeValue(forKey: provider), id: id, task: task)
            if !isRefreshing { isRefreshing = true }
        } else {
            queued[provider] = Job(id: id, task: task)
        }
        return task
    }

    func share() async {
        deferredSharing?.cancel()
        deferredSharing = nil
        guard !connectivity.isAsleep else { return }
        if let sharing {
            if sharing.isCancelled {
                await sharing.value
                await share()
                return
            }
            shareAgain = true
            await sharing.value
            return
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.shareAgain = false
                await self.shareReadings(now: self.sharingClock())
            } while self.shareAgain && !Task.isCancelled
            self.sharing = nil
            if !Task.isCancelled {
                self.scheduleSharing()
                self.startMaintenance()
            }
        }
        sharing = task
        await task.value
    }

    private func scheduleSharing() {
        guard !connectivity.isAsleep else { return }
        let now = sharingClock()
        scheduleSharing(relayEnvelope(at: now), now: now)
    }

    private func scheduleSharing(_ envelope: RelayEnvelope, now: Date) {
        guard !connectivity.isAsleep else { return }
        let due = relay?.nextPublishDate(envelope, now: now)
        if deferredSharing != nil, let due, due > now, due == sharingDue { return }
        deferredSharing?.cancel()
        deferredSharing = nil
        sharingDue = due
        guard let due else { return }
        let wait = waitBeforeSharing
        deferredSharing = Task { @MainActor [weak self] in
            do { try await wait(max(0.01, due.timeIntervalSince(now))) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.deferredSharing = nil
            await self.share()
        }
    }

    private func shareReadings(now: Date) async {
        let envelope = relayEnvelope(at: now)
        await relay?.publish(envelope, now: now)
        let relayed = Provider.allCases.filter { settings.isEnabled($0) }
        guard !Task.isCancelled else { return }
        await relay?.publishHistory(history.relayHistory(for: relayed), now: sharingClock())
        guard !Task.isCancelled else { return }
        await sendAlerts(for: envelope.usageProviders, now: sharingClock())
    }

    private func startMaintenance() {
        guard maintenance == nil, let relay else { return }
        let now = sharingClock()
        let id = UUID()
        maintenanceID = id
        maintenance = Task { @MainActor [weak self] in
            await relay.pruneEventsIfDue(now: now)
            guard let self, self.maintenanceID == id else { return }
            self.maintenance = nil
        }
    }

    private func collect(_ provider: Provider, targeted: Bool) async {
        guard !Task.isCancelled, settings.isEnabled(provider), let client = clients[provider] else { return }
        let now = retryClock()
        let check = AutomaticCheck(started: checkClock(), wasResting: retryAvailableAt(for: provider, at: now) != nil)
        if !targeted { automaticChecks[provider] = check }
        let viewers = liveViewers
        let previousAttempt = lastAttemptAt[provider]
        let retry = retryWaits[provider]
        if check.wasResting {
            running[provider]?.localOnly = true
            guard let snapshot = await readingBetweenCalls(provider, client: client), !Task.isCancelled else { return }
            if viewers == liveViewers { recordCheck(provider, result: .success(snapshot)) }
            apply(provider: provider, result: .success(snapshot))
            retryWaits[provider] = retry
            if responder.isLive(at: demandClock()) { scheduleSharing() }
            return
        }
        lastAttemptAt[provider] = now
        checkingSince[provider] = now
        var refusedLogin: String?
        defer {
            checkingSince[provider] = nil
            rememberWait(for: provider, login: refusedLogin)
        }
        let startedAt = recoveryClock()
        let readAccount = codexAccount
        let account = provider == .openai ? await BlockingIO.run { readAccount() } : nil
        let login = await waitLogin(provider)
        let reach = TokenroomHTTP.Reach()
        var result: Result<QuotaSnapshot, ProviderError>
        var revision: APIKeyClient.Revision?
        var savedWait: RetryWait?
        if let keyClient = client as? APIKeyClient {
            (result, revision, savedWait) = await SavedKeyValidation.fetch(
                using: keyClient, validation: running[provider]?.validation, readingRevision: readingRevisions[provider],
                lastChecked: lastChecked(provider), reach: reach
            ) { self.retryClock() }
        } else {
            result = Task.isCancelled ? .failure(.unreachable) : await client.fetchWithinBudget(reach: reach)
        }
        if let login, case .failure(.rateLimited) = result, let current = await waitLogin(provider), LoginRenewals.lead(from: login, to: current) {
            refusedLogin = current
        }
        guard !Task.isCancelled else {
            lastAttemptAt[provider] = previousAttempt
            return
        }
        if reach.neverLeftTheDevice {
            lastAttemptAt[provider] = previousAttempt
            connectivity.neverLeft(provider)
            retryOnceOnline()
            if connectivity.returned(after: startedAt.addingTimeInterval(-Self.networkSettles)) { recoverSoon() }
        } else if connectivity.gotOut(provider) {
            relay?.connectionReturned(isProven: true)
        }
        if case .success(let snapshot) = result, Self.replayedBridge(snapshot, after: rawSnapshots[provider]) { return }
        if targeted, provider.minimumInterval == 0 {
            if case .success = result {
                automaticChecks[provider] = check
            } else {
                automaticChecks[provider] = nil
            }
        }
        if provider == .openai, case .success(let direct) = result {
            if let account, account == codexBaselineAccount, let previous = rawSnapshots[provider] {
                result = .success(CodexSessionReader.reconciling(direct, with: previous))
            }
            codexBaselineAccount = account
        }
        if case .success = result, client is APIKeyClient { readingRevisions[provider] = revision }
        if let savedWait {
            readingRevisions[provider] = revision
            lastAttemptAt[provider] = savedWait.recordedAt
            if revision != nil, case .live = statuses[provider],
               let checked = checkedAt[provider], checked > savedWait.recordedAt {
                retryWaits[provider] = savedWait
                lastAttemptAt[provider] = checked
                return
            }
        }
        if viewers == liveViewers { recordCheck(provider, result: result) }
        apply(provider: provider, result: result, limitedAt: savedWait?.recordedAt)
        if responder.isLive(at: demandClock()) { scheduleSharing() }
        if case .failure(.signedOut) = result { lastAttemptAt[provider] = previousAttempt }
    }

    private func waitLogin(_ provider: Provider) async -> String? {
        guard let stamp = waitLogins[provider] else { return nil }
        return await BlockingIO.run { stamp() }
    }

    private func rememberWait(for provider: Provider, login: String? = nil) {
        let wait = retryWaits[provider]
        let saved = settings.providerWaits
        var waits = saved
        waits.record(provider, wait?.holds(at: retryClock()) == true ? wait : nil, login: login)
        if waits != saved { settings.providerWaits = waits }
    }

    private func retryOnceOnline() {
        guard offlineRetry == nil, !connectivity.retrying.isEmpty else { return }
        let wait = waitBeforeOfflineRetry
        offlineRetry = Task { [weak self] in
            while !Task.isCancelled {
                await wait()
                guard let self, !Task.isCancelled else { return }
                let pending = self.connectivity.retrying
                if !pending.isEmpty { await self.refresh(force: true, providers: Array(pending)) }
                guard !Task.isCancelled else { return }
                self.connectivity.retried(pending)
                if self.connectivity.retrying.isEmpty {
                    self.offlineRetry = nil
                    return
                }
            }
        }
    }

    private func stopRecovering() {
        offlineRetry?.cancel()
        offlineRetry = nil
        recovery?.cancel()
        recovery = nil
    }

    func networkReturned() {
        connectivity.networkReturned(at: recoveryClock())
        recoverSoon()
    }

    private func recoverSoon() {
        connectivity.keep { settings.isEnabled($0) }
        guard !connectivity.isAsleep, recovery == nil, !connectivity.unreached.isEmpty || relay?.triesOnReturn == true else { return }
        let delay = connectivity.recoveryDelay(at: recoveryClock())
        let wait = waitBeforeRecovery
        recovery = Task { [weak self] in
            do { try await wait(delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let began = self.recoveryClock()
            let unreached = self.connectivity.unreached
            self.connectivity.beginRecovery(at: began)
            self.relay?.connectionReturned()
            if unreached.isEmpty {
                await self.share()
            } else {
                await self.refresh(force: true, providers: Array(unreached))
            }
            guard !Task.isCancelled else { return }
            self.connectivity.endRecovery()
            self.recovery = nil
            if self.connectivity.returned(after: began) { self.recoverSoon() }
        }
    }

    func newsBecameVisible() {
        guard liveNews == nil, let news else { return }
        liveNews = Task { [weak self] in
            await news.keepCurrent(
                preferences: { self?.settings.alertPreferences ?? AlertPreferences() },
                isAllowed: { self?.settings.newsEnabled == true }
            )
        }
    }

    func newsHidden() {
        liveNews?.cancel()
        liveNews = nil
    }

    func refreshNews(force: Bool = false, now: Date = .now, waitsForFollowUp: Bool = false) async {
        guard settings.newsEnabled, let news else { return }
        await news.refresh(maxAge: force ? 0 : nil, preferences: settings.alertPreferences, notifies: settings.showsAlertsOnMac, now: now,
                           waitsForFollowUp: waitsForFollowUp)
    }

    private func sendAlerts(for providers: [RelayProvider], now: Date) async {
        let preferences = await currentAlertPreferences(now: now)
        alertLedger.process(providers, preferences: preferences, now: now)
        let due = alertLedger.due(preferences: preferences, now: now)
        guard !due.isEmpty else {
            alertLedger.save(to: cache.directory)
            return
        }
        var delivery: AlertLedger.Delivery?
        if sendsAlertsToiCloud, let relay {
            delivery = await relay.sendAlerts(due, now: sharingClock())
        }
        let shown = alertLedger.settle(due, delivery: delivery, showsHere: settings.showsAlertsOnMac, now: now)
        if !shown.isEmpty {
            MacAlerts.post(shown)
        }
        alertLedger.save(to: cache.directory)
    }

    var sendsAlertsToiCloud: Bool {
        relay.map { $0.isAvailable && $0.isEnabled } ?? false
    }

    func currentAlertPreferences(now: Date = .now) async -> AlertPreferences {
        followTimeZone()
        let local = settings.alertPreferences
        let preferences = await relay?.syncAlertPreferences(local: local, now: now) ?? local
        if preferences != local {
            if settings.alertPreferences == local {
                settings.alertPreferences = preferences
            } else {
                settings.alertPreferences = AlertPreferences.merged(base: local, local: settings.alertPreferences, remote: preferences)
            }
        }
        return settings.alertPreferences
    }

    func updateAlertPreferences(_ change: (inout AlertPreferences) -> Void, now: Date = .now) {
        var preferences = settings.alertPreferences
        change(&preferences)
        guard preferences != settings.alertPreferences else { return }
        preferences.updatedAt = now
        settings.alertPreferences = preferences
        guard relay != nil else { return }
        Task { _ = await currentAlertPreferences() }
    }

    private func followTimeZone() {
        let zone = currentTimeZone().identifier
        let followed = settings.followedTimeZone
        guard followed != zone else { return }
        settings.followedTimeZone = zone
        if followed == nil, relay?.hasSharedAlertPreferences == true { return }
        guard settings.alertPreferences.timeZoneID != zone else { return }
        settings.alertPreferences.timeZoneID = zone
    }

    func pace(for provider: Provider, now: Date = .now) -> Pace? {
        let status = presentationStatus(for: provider, at: now)
        guard let snapshot = status.snapshot, let window = snapshot.windows.first,
              window.observedAt.map({ ReadingFreshness.isStale($0, now: now) }) != true,
              !ReadingFreshness.isFuture(lastChecked(provider) ?? snapshot.fetchedAt, now: now) else { return nil }
        return Pace.evaluate(
            used: window.usedPercent,
            kind: window.kind,
            resetsAt: window.resetsAt,
            startsAt: window.startsAt,
            windowSeconds: window.windowSeconds,
            samples: history.samples(provider: provider, window: window.id),
            isStale: status.isStale,
            now: now
        )
    }

    func windowPaces(for provider: Provider, now: Date = .now, status rawStatus: ProviderStatus? = nil) -> [String: Pace] {
        let status = rawStatus ?? presentationStatus(for: provider, at: now)
        guard let snapshot = status.snapshot else { return [:] }
        let relay = RelayProvider(provider: provider, status: status, checkedAt: lastChecked(provider))
        var paces: [String: Pace] = [:]
        for window in relay.windows {
            guard window.observedAt.map({ ReadingFreshness.isStale($0, now: now) }) != true,
                  !ReadingFreshness.isFuture(lastChecked(provider) ?? snapshot.fetchedAt, now: now) else { continue }
            paces[window.id] = UsageRanking.pace(
                for: relay.timedQuota(window),
                isStale: status.isStale,
                samples: history.samples(provider: provider, window: window.id),
                now: now
            )
        }
        return paces
    }

    func weeks(for provider: Provider) -> [String: UsageHistory] {
        history.weeks(for: provider)
    }

    var bankedResets: (count: Int, providers: [Provider]) {
        bankedResets(among: connectedProviders)
    }

    func bankedResets(among connected: [Provider]) -> (count: Int, providers: [Provider]) {
        var count = 0
        var providers: [Provider] = []
        for provider in connected {
            if let available = statuses[provider]?.snapshot?.availableBanked(at: presentationNow)?.available, available > 0 {
                count += available
                providers.append(provider)
            }
        }
        return (count, providers)
    }

    private func recordCheck(_ provider: Provider, result: Result<QuotaSnapshot, ProviderError>) {
        guard !liveViewers.isEmpty else { return }
        let key = provider.rawValue
        guard case .success(let snapshot) = result else {
            liveChecks[key] = "failed"
            return
        }
        guard let update = Self.checkOutcome(snapshot, after: rawSnapshots[provider]) else { return }
        liveChecks[key] = update
    }

    nonisolated static func replayedBridge(_ snapshot: QuotaSnapshot, after previous: QuotaSnapshot?) -> Bool {
        guard snapshot.provider == .claude, snapshot.source == "bridge", !snapshot.windows.isEmpty,
              let previous, previous.provider == .claude else { return false }
        return snapshot.windows.allSatisfy { window in
            guard let older = previous.windows.first(where: { $0.id == window.id }) else { return false }
            return (window.observedAt ?? snapshot.fetchedAt) <= (older.observedAt ?? previous.fetchedAt)
        }
    }

    nonisolated static func checkOutcome(_ snapshot: QuotaSnapshot, after previous: QuotaSnapshot?) -> String? {
        guard !replayedBridge(snapshot, after: previous) else { return nil }
        let partial = snapshot.windows.contains { ($0.observedAt ?? snapshot.fetchedAt) > snapshot.fetchedAt }
        guard let previous else { return partial ? "partial" : "checked" }
        if partial {
            let advanced = snapshot.windows.contains { window in
                guard let at = window.observedAt, at > snapshot.fetchedAt else { return false }
                let old = previous.windows.first { $0.id == window.id }
                return at > (old?.observedAt ?? previous.fetchedAt)
            }
            if advanced { return "partial" }
        }
        guard snapshot.fetchedAt > previous.fetchedAt else { return nil }
        return sameUsage(previous, snapshot) ? "same" : "changed"
    }

    nonisolated static func sameUsage(_ previous: QuotaSnapshot?, _ current: QuotaSnapshot) -> Bool {
        guard var previous else { return false }
        var current = current
        for index in previous.windows.indices {
            previous.windows[index].observedAt = nil
            previous.windows[index].observationSource = nil
        }
        for index in current.windows.indices {
            current.windows[index].observedAt = nil
            current.windows[index].observationSource = nil
        }
        return usageEqual(previous, current)
    }

    private func liveReport(at now: Date) -> RelayLive? {
        guard relay?.isAvailable == true else { return nil }
        var report = responder.relayLive
        guard report.isLive(at: now), !report.served.isEmpty else { return report }
        var dates: [String: Date] = [:]
        for provider in Provider.allCases where settings.isEnabled(provider) {
            let earliest = lastAttemptAt[provider]?.addingTimeInterval(provider.minimumInterval) ?? .distantPast
            let gate = max(earliest, retryWaits[provider]?.end(at: now) ?? .distantPast)
            if running[provider] == nil, gate > now, gate.timeIntervalSince(now) <= ProviderStatus.longestRetry {
                dates[provider.rawValue] = gate
            }
        }
        let checks = liveChecks.filter { key, _ in Provider(rawValue: key).map { settings.isEnabled($0) } == true }
        report.checks = checks.isEmpty ? nil : checks
        report.eligibleAt = dates.isEmpty ? nil : dates
        return report
    }

    func relayEnvelope(at now: Date) -> RelayEnvelope {
        let providers = Provider.allCases.filter { settings.isEnabled($0) }.map { provider in
            var relayed = RelayProvider(provider: provider, status: statuses[provider] ?? .loading, checkedAt: checkedAt[provider])
            let at = max(now, checkedAt[provider] ?? now)
            let paces = windowPaces(for: provider, now: at, status: showsGrokExtra(provider) ? statuses[provider] : nil)
            for index in relayed.windows.indices where relayed.windows[index].isMetered {
                if let pace = paces[relayed.windows[index].id] {
                    relayed.windows[index].pace = RelayPace(runsOutAt: pace.runsOutAt)
                }
            }
            return relayed
        }
        return RelayEnvelope(
            producer: "mac",
            appVersion: TokenroomIdentity.version,
            checkedAt: now,
            providers: providers,
            live: liveReport(at: now),
            sharedXSource: settings.sharedXSource?.rawValue
        )
    }

    var menuMeters: [MenuMeter] {
        let now = presentationNow
        let sharedSource = activeSharedXSource
        return popoverProviders.compactMap { provider in
            guard settings.showsInMenuBar(provider) else { return nil }
            let status = presentationStatus(for: provider, at: now)
            switch status {
            case .signedOut, .notEntitled, .expired(_, nil), .unreachable(nil), .unreadable(nil):
                return nil
            case .loading, .rateLimited(_, nil):
                return MenuMeter(
                    provider: provider,
                    valueText: "--",
                    usedPercent: 0,
                    isStale: false,
                    isPlaceholder: true
                )
            case .live(let snapshot), .stale(let snapshot), .unreachable(let snapshot?), .unreadable(let snapshot?),
                 .expired(_, let snapshot?), .rateLimited(_, let snapshot?):
                guard snapshot.windows.first?.isMetered ?? true else { return nil }
                var relay = RelayProvider(provider: provider, status: status, checkedAt: lastChecked(provider))
                let current = relay.windows.filter { !relay.isIndividuallyStale($0, now: now) }
                if current.contains(where: \.isMetered) { relay.windows = current }
                var paces: [String: Pace?] = [:]
                let menuPace: (RelayWindow) -> Pace? = { [self] window in
                    if let cached = paces[window.id] { return cached }
                    let result = UsageRanking.pace(
                        for: relay.timedQuota(window),
                        isStale: status.isStale,
                        samples: history.samples(provider: provider, window: window.id),
                        now: now
                    )
                    paces.updateValue(result, forKey: window.id)
                    return result
                }
                guard let shown = UsageRanking.leadWindow(for: relay, now: now, pace: menuPace) else { return nil }
                let staleWindow = relay.isIndividuallyStale(shown, now: now)
                let stale = status.isStale || staleWindow
                let checked = staleWindow ? relay.effectiveCheckedAt(for: shown) : relay.checkedAt ?? snapshot.fetchedAt
                let pair = relay.weeklyPair(now: now)
                let pace = staleWindow ? nil : menuPace(shown)
                let tracks = settings.menuStyle == .meters && (sharedSource != provider || provider == .grok)
                    ? relay.quotaTracks(now: now)?.prioritizing(in: relay, now: now, pace: menuPace) : nil
                let attention: String?
                if let tracks {
                    let blocker = pair?.sharedLimit ?? pair?.blockedSession
                    let notes = relay.quotaWindows.compactMap { window -> String? in
                        guard window.isMetered, !tracks.contains(window), window.id != blocker?.id else { return nil }
                        if window.isAwaitingReading(at: now) { return "\(window.displayTitle): Reset · awaiting reading" }
                        if window.used >= 100 { return "\(window.displayTitle) limit reached" }
                        return "\(window.displayTitle) \(ReadingText.usedPercentText(window))% used"
                    }
                    attention = notes.isEmpty ? nil : notes.joined(separator: ", ")
                } else if let pair {
                    var notes = relay.pendingQuotas(now: now).map { ReadingText.caption($0, now: now) }
                    if pair.full.windowKind == .session, let primary = relay.primaryWindow,
                       primary.windowKind == .weekly, primary.id != pair.other.id, primary.used < 100,
                       !primary.isAwaitingReading(at: now), !relay.isIndividuallyStale(primary, now: now) {
                        notes.append("\(primary.displayTitle) \(ReadingText.usedPercentText(primary))% used")
                    }
                    attention = notes.isEmpty ? nil : notes.joined(separator: ", ")
                } else if staleWindow {
                    attention = shown.isAwaitingReading(at: now) ? "Reset · awaiting reading" : nil
                } else {
                    attention = ReadingText.attention(relay, now: now, lead: shown)
                }
                let awaiting = shown.isAwaitingReading(at: now)
                func barPace(_ window: RelayWindow) -> PaceTone {
                    guard !stale, !awaiting else { return .unavailable }
                    return .reading(window: relay.timedQuota(window), pace: menuPace(window), now: now)
                }
                let namesTheWindow = !awaiting && relay.primaryWindowID != shown.id
                return MenuMeter(
                    provider: provider,
                    valueText: ReadingText.usedPercentText(shown),
                    usedPercent: shown.used,
                    isStale: stale || awaiting,
                    isPlaceholder: false,
                    isAwaitingReading: awaiting,
                    attention: attention,
                    windowLabel: namesTheWindow ? shown.displayTitle : nil,
                    urgency: awaiting ? 0 : (stale ? UsageRanking.urgency(pace) : UsageRanking.urgency(of: shown, pace: pace)),
                    runsOutAt: awaiting ? nil : pace?.runsOutAt,
                    lastReading: stale ? RelativeTime.ago(checked, now: now) : nil,
                    planName: sharedSource != nil ? usageTitle(provider) : nil,
                    showsSharedXPlan: sharedSource == provider,
                    weeklyPair: pair,
                    tracks: tracks,
                    barPace: barPace(tracks?.outer ?? shown),
                    secondBarPace: tracks.map { barPace($0.inner) } ?? .unavailable
                )
            }
        }
    }

    var activeSharedXSource: Provider? {
        guard let source = settings.sharedXSource, settings.isEnabled(source),
              statuses[source]?.snapshot?.windows.first?.kind == .weekly else { return nil }
        return source
    }

    func isHiddenSharedXAlias(_ provider: Provider) -> Bool {
        guard let source = activeSharedXSource,
              !XSubscription.includes(provider, using: source),
              !showsGrokExtra(provider),
              let snapshot = statuses[provider]?.snapshot
        else { return false }
        if provider == .cursor, snapshot.windows.first?.kind != .weekly {
            return false
        }
        return true
    }

    func liveDueProviders(floor: TimeInterval, now: Date = .now) -> [Provider] {
        let aliasFloor = max(floor, max(settings.refreshInterval, 60))
        return Provider.allCases.filter { provider in
            guard settings.isEnabled(provider) else { return false }
            guard let last = lastAttemptAt[provider] else { return true }
            let spacing = isHiddenSharedXAlias(provider) ? aliasFloor : floor
            return !(0..<spacing).contains(now.timeIntervalSince(last))
        }
    }

    func showsGrokExtra(_ provider: Provider) -> Bool {
        guard provider == .grok, let source = activeSharedXSource, source != provider else { return false }
        return statuses[provider]?.snapshot?.windows.contains { $0.id == "on-demand" } == true
    }

    func usageTitle(_ provider: Provider) -> String {
        if provider == activeSharedXSource { return XSubscription.name }
        return showsGrokExtra(provider) ? XSubscription.extraName : provider.displayName
    }

    var checkingProviders: [Provider] { popoverProviders.filter { checkingSince[$0] != nil } }

    var popoverProviders: [Provider] {
        let source = activeSharedXSource
        return Provider.allCases.filter { settings.isEnabled($0) && (XSubscription.includes($0, using: source) || showsGrokExtra($0)) }
    }

    var connectedProviders: [Provider] {
        let now = presentationNow
        return UsageRanking.sorted(popoverProviders.filter { !isDisconnected($0) }, provider: { provider in
            RelayProvider(provider: provider, status: presentationStatus(for: provider, at: now), checkedAt: lastChecked(provider))
        }, now: now, windowPace: { provider, window in
            UsageRanking.pace(for: window, isStale: presentationStatus(for: provider, at: now).isStale,
                              samples: history.samples(provider: provider, window: window.id), now: now)
        })
    }

    var disconnectedProviders: [Provider] {
        popoverProviders.filter { isDisconnected($0) }
    }

    private func isDisconnected(_ provider: Provider) -> Bool {
        (statuses[provider] ?? .loading).isDisconnected
    }

    func accountCaption(_ provider: Provider) -> String {
        let status = statuses[provider] ?? .loading
        switch status {
        case .loading:
            return "Checking…"
        case .live:
            return "Connected"
        case .stale, .unreachable(.some):
            return "Connected · last good reading"
        case .signedOut:
            return "Not signed in"
        case .expired(_, .some):
            return "Session expired · last good reading"
        case .expired(_, nil):
            return "Session expired"
        case .notEntitled:
            return "Not on this plan"
        case .rateLimited(let until, _):
            return "Rate limited · next try \(until.formatted(date: .omitted, time: .shortened))"
        case .unreachable(nil):
            return "Couldn't reach \(provider.displayName)"
        case .unreadable(.some):
            return "Couldn't read response · last good reading"
        case .unreadable(nil):
            return "Couldn't read \(provider.displayName)'s response"
        }
    }

    func lastChecked(_ provider: Provider) -> Date? {
        checkedAt[provider] ?? statuses[provider]?.snapshot?.fetchedAt
    }

    func budgetUnit(for provider: Provider, region: String? = nil) -> String {
        BudgetReferencePreferences.editorUnit(for: provider, region: region,
            readingUnit: (rawSnapshots[provider] ?? statuses[provider]?.snapshot)?.budgetUnit)
    }

    func budgetDidChange(for provider: Provider) {
        guard let raw = rawSnapshots[provider], statuses[provider]?.snapshot != nil else { return }
        let snapshot = raw.applyingBudget(reference: settings.budgetReference(for: provider))
        switch statuses[provider] {
        case .live: statuses[provider] = .live(snapshot)
        case .stale: statuses[provider] = .stale(snapshot)
        case .expired(let message, _): statuses[provider] = .expired(message, cached: snapshot)
        case .rateLimited(let until, _): statuses[provider] = .rateLimited(until: until, cached: snapshot)
        case .unreachable: statuses[provider] = .unreachable(cached: snapshot)
        case .unreadable: statuses[provider] = .unreadable(cached: snapshot)
        default: return
        }
        snapshotsDirty = true
        persistLiveSnapshots()
    }

    func dismissLegacyNotice() {
        LegacyMigration.dismissNotice()
        showsLegacyNotice = false
    }

    func quitLegacyApp() {
        LegacyMigration.quitLegacyApp()
    }

    static var defaultClients: [any ProviderClient] {
        var clients: [any ProviderClient] = [
            GrokClient(), GrokBotClient(), ClaudeClient(), OpenAIClient(), CursorClient(),
            CopilotClient(), AntigravityClient(), DevinClient(),
        ]
        for provider in Provider.allCases where provider.usesAPIKey {
            var client = APIKeyClient(provider: provider, keys: CredentialReaders.apiKeys)
            if provider.access == .codingPlanKey {
                client.localCredential = { try LocalKeys.credential(for: $0) }
            }
            clients.append(client)
        }
        return clients
    }

    private func apply(provider: Provider, result: Result<QuotaSnapshot, ProviderError>, limitedAt: Date? = nil) {
        let now = limitedAt ?? retryClock()
        switch result {
        case .success(let raw):
            rawSnapshots[provider] = raw
            let snapshot = raw.applyingBudget(reference: settings.budgetReference(for: provider))
            checkedAt[provider] = snapshot.fetchedAt
            retryWaits[provider] = nil
            history.record(snapshot, now: now)
            if case .live(let old) = statuses[provider], Self.usageEqual(old, snapshot) {
                return
            }
            statuses[provider] = .live(snapshot)
            snapshotsDirty = true
        case .failure(let error):
            if error == .noActiveLimit { rawSnapshots[provider] = nil }
            var previous = statuses[provider]
            if limitedAt != nil, readingRevisions[provider] == nil {
                previous = nil
                rawSnapshots[provider] = nil
                checkedAt[provider] = nil
            }
            let next = ProviderStatus.failure(error, previous: previous, lastChecked: checkedAt[provider], now: now)
            if let until = ProviderStatus.retryDate(after: error, now: now) {
                retryWaits[provider] = RetryWait(until: until, recordedAt: now)
            }
            logger.error("refresh failed \(provider.rawValue, privacy: .public) \(error.logClass, privacy: .public)")
            if statuses[provider] != next {
                statuses[provider] = next
                snapshotsDirty = true
            }
        }
    }

    nonisolated static func usageEqual(_ a: QuotaSnapshot, _ b: QuotaSnapshot) -> Bool {
        var a = a
        a.fetchedAt = b.fetchedAt
        a.source = b.source
        if sameMinute(a.resetsAt, b.resetsAt) {
            a.resetsAt = b.resetsAt
        }
        for index in a.windows.indices {
            guard let match = b.windows.first(where: { $0.id == a.windows[index].id }) else { continue }
            if sameMinute(a.windows[index].resetsAt, match.resetsAt) {
                a.windows[index].resetsAt = match.resetsAt
            }
            if sameMinute(a.windows[index].startsAt, match.startsAt) {
                a.windows[index].startsAt = match.startsAt
            }
        }
        return a == b
    }

    private nonisolated static func sameMinute(_ lhs: Date?, _ rhs: Date?) -> Bool {
        guard let lhs, let rhs else { return false }
        return abs(lhs.timeIntervalSince(rhs)) < 60
    }

    private func persistLiveSnapshots() {
        guard snapshotsDirty else { return }
        snapshotsDirty = false
        var snapshots: [Provider: QuotaSnapshot] = [:]
        for (provider, status) in statuses {
            if let snapshot = status.snapshot {
                snapshots[provider] = snapshot
            }
        }
        cache.save(snapshots)
    }
}
