import Foundation
import Observation
import OSLog
import WatchConnectivity
import WatchKit
import WidgetKit

@Observable
@MainActor
final class WatchStore {
    static let backgroundTaskID = "app.tokenroom.watch.refresh"
    static let resetSoonKind = "watch.resetSoon"
    static let backgroundInterval: TimeInterval = 15 * 60
    static let readBudget: TimeInterval = 10
    static let phoneBudget: TimeInterval = 16

    typealias Problem = WatchProblem

    private(set) var cache: ReadingCache?
    var isRefreshing: Bool { refreshGate.isRefreshing }
    private(set) var problem: Problem?
    var openedProvider: String?
    private(set) var phoneOffersConnect = false
    private(set) var phoneReachable = false

    var canOpenConnectOnPhone: Bool {
        phoneOffersConnect && phoneReachable
    }
    private var refreshGate = WatchRefreshGate()
    private var accountGate = WatchAccountGate(signedOutAt: AppGroup.defaults.object(forKey: "watchSignedOutAt") as? Date)
    private var persistedCache: ReadingCache?
    private var pendingPhone: ReadingCache?
    private var accountRevision = 0
    private let cacheURL = ReadingCache.defaultURL
    private let pendingURL = WatchPendingHandoff.defaultURL
    private let link = PhoneLink()
    private var showsSample = false
    private var showsEmpty = false

    init() {
        let loaded = WatchCacheAccess.load(at: cacheURL, defaults: AppGroup.defaults)
        cache = loaded
        persistedCache = loaded
        pendingPhone = WatchPendingHandoff.load(at: pendingURL, signedOutAt: accountGate.signedOutAt)
        #if DEBUG
        if UserDefaults.standard.string(forKey: "TokenroomWatchScenario") == "states" {
            cache = Self.statesScenarioCache()
            showsSample = true
        } else if UserDefaults.standard.string(forKey: "TokenroomWatchScenario") == "edge" {
            cache = Self.edgeScenarioCache()
            showsSample = true
        } else if UserDefaults.standard.bool(forKey: "sampleMode") {
            cache = SampleData.cache()
            showsSample = true
        }
        if UserDefaults.standard.bool(forKey: "TokenroomEmpty") {
            cache = nil
            showsEmpty = true
        }
        if let link = UserDefaults.standard.string(forKey: "TokenroomOpen").flatMap(URL.init(string:)),
           case .provider(let id) = DeepLink(link) {
            openedProvider = id
        }
        #endif
        link.onCache = { [weak self] cache in
            self?.receivePhone(cache)
        }
        link.onConnectAvailable = { [weak self] available in
            self?.phoneOffersConnect = available
        }
        link.onReachability = { [weak self] reachable in
            self?.phoneReachable = reachable
        }
        link.activate()
    }

    func items(at date: Date) -> [ReadingCache.Item] {
        guard cache?.isSample == true || (AppGroup.defaults.object(forKey: WatchCacheAccess.cutoffKey) as? Date) == accountGate.signedOutAt else { return [] }
        return cache?.presented(at: date).items ?? []
    }

    func item(id: String, at date: Date = .now) -> ReadingCache.Item? {
        items(at: date).reading(for: id, provider: \.provider)
    }

    func refresh(force: Bool = false, background: Bool = false, now: Date = .now) async {
        guard !showsEmpty else { return }
        guard WatchCacheAccess.mayReplace(cache, showsSample: showsSample) else { return }
        _ = synchronizeAccountCutoff()
        adoptValidatedDiskCache()
        let previousRefresh = refreshGate.lastRefresh
        guard refreshGate.begin(force: force, background: background, now: now) else { return }
        defer {
            let followUp = refreshGate.finishWithMode()
            if followUp.shouldRetry {
                Task { await refresh(force: true, background: followUp.background) }
            }
        }
        let revision = accountRevision
        var cutoff = currentCutoff
        let link = self.link
        let known = cache
        let readCloud: @Sendable () async -> RelayReadings.Outcome = {
            await TimeLimit.run(Self.readBudget, otherwise: .failed) { await RelayReadings.read(now: now, known: known) }
        }
        let readPhone: @Sendable () async -> ReadingCache? = {
            await TimeLimit.run(Self.phoneBudget, otherwise: Optional<ReadingCache>.none) { await link.refreshReadings() }
        }
        func applyCloud(_ outcome: RelayReadings.Outcome) -> Bool {
            guard revision == accountRevision, currentCutoff == cutoff else {
                _ = refreshGate.begin(force: true, background: background, now: .now)
                return false
            }
            applyCloudOutcome(outcome, now: now)
            cutoff = currentCutoff
            return true
        }
        func applyPhone(_ phoneCache: ReadingCache?) {
            guard revision == accountRevision, currentCutoff == cutoff else {
                _ = refreshGate.begin(force: true, background: background, now: .now)
                return
            }
            SyncHealthLog.record(.phoneReply, phoneCache == nil ? .unavailable : .ok, in: AppGroup.defaults)
            if let phoneCache { receivePhone(phoneCache) }
        }
        if background {
            await WatchRefreshOrder.runBackground(
                cloud: readCloud,
                phone: readPhone,
                applyCloud: applyCloud,
                shouldWakePhone: { outcome in
                    WatchBackgroundPhoneWake.shouldWake(after: outcome, cache: cache, now: now)
                },
                applyPhone: applyPhone
            )
        } else {
            await WatchRefreshOrder.run(
                cloud: readCloud,
                phone: readPhone,
                applyCloud: applyCloud,
                applyPhone: applyPhone
            )
        }
        if let previousRefresh, cache?.resetDates(after: previousRefresh, through: now).isEmpty == false {
            WidgetCenter.shared.reloadTimelines(ofKind: Self.resetSoonKind)
        }
    }

    private var currentCutoff: Date? {
        AppGroup.defaults.object(forKey: WatchCacheAccess.cutoffKey) as? Date
    }

    private func applyCloudOutcome(_ outcome: RelayReadings.Outcome, now: Date) {
        switch outcome {
        case .readings(let fresh):
            SyncHealthLog.record(.cloudRead, .ok, in: AppGroup.defaults)
            WatchCacheAccess.noteAccountAvailable(in: AppGroup.defaults)
            adoptValidatedDiskCache()
            accountGate.confirmAvailable()
            problem = nil
            apply(fresh)
            applyPendingPhone()
        case .partial(let fresh):
            SyncHealthLog.record(.cloudRead, .failed, in: AppGroup.defaults)
            WatchCacheAccess.noteAccountAvailable(in: AppGroup.defaults)
            adoptValidatedDiskCache()
            accountGate.confirmAvailable()
            apply(fresh)
            applyPendingPhone()
        case .noAccount:
            SyncHealthLog.record(.cloudRead, .noAccount, in: AppGroup.defaults)
            confirmNoAccount(at: WatchHandoffAcceptance.signOutCutoff(now: now, recordedCutoff: currentCutoff, held: pendingPhone))
            applyPendingPhone()
        case .failed:
            SyncHealthLog.record(.cloudRead, .failed, in: AppGroup.defaults)
            adoptValidatedDiskCache()
            accountGate.note(.readFailed)
            problem = .unreachable
            applyPendingPhone()
        case .unavailable:
            SyncHealthLog.record(.cloudRead, .unavailable, in: AppGroup.defaults)
            if cache == nil {
                cache = SampleData.cache(now: now)
            }
            problem = nil
        }
    }

    private func confirmNoAccount(at date: Date) {
        if WatchCacheAccess.isStillSignedOut(in: AppGroup.defaults), currentCutoff == accountGate.signedOutAt {
            accountGate.note(.noAccount)
            problem = .noAccount
            return
        }
        clearSignedOutAccount(at: date)
    }

    private func clearSignedOutAccount(at date: Date) {
        accountGate.signOut(at: date)
        WatchCacheAccess.confirmNoAccount(in: AppGroup.defaults, at: date)
        accountGate.note(.noAccount)
        if pendingPhone.map({ $0.savedAt <= date }) != false { clearPendingPhone() }
        problem = .noAccount
        let empty = ReadingCache(savedAt: date, isSample: false, items: [])
        cache = empty
        if let cacheURL {
            do {
                try empty.save(to: cacheURL)
                persistedCache = empty
            } catch {
                persistedCache = nil
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        WatchComplicationReloadSchedule.record(empty, cutoff: date, at: date, in: AppGroup.defaults)
        WidgetCenter.shared.invalidateRelevance(ofKind: Self.resetSoonKind)
    }

    private func adoptValidatedDiskCache() {
        guard WatchCacheAccess.mayReplace(cache, showsSample: showsSample) else { return }
        let recovered = WatchCacheRecovery.recover(cache, at: cacheURL, defaults: AppGroup.defaults)
        guard recovered != cache else { return }
        cache = recovered
        persistedCache = recovered
        if problem == .noAccount { problem = nil }
    }

    func becameActive(now: Date = .now) {
        guard !showsEmpty else { return }
        guard WatchCacheAccess.mayReplace(cache, showsSample: showsSample) else { return }
        _ = synchronizeAccountCutoff()
        adoptValidatedDiskCache()
        if let cache {
            _ = reconcileComplications(for: cache, at: now, background: false)
        }
    }

    @discardableResult
    private func reconcileComplications(
        for cache: ReadingCache,
        at now: Date,
        background: Bool,
        reloadWhenShown: Bool = false
    ) -> Bool {
        let defaults = AppGroup.defaults
        let cutoff = accountGate.signedOutAt
        let reloads = WidgetReloadLog.count(lastDayBefore: now, defaults: defaults)
        guard WatchComplicationReloadSchedule.needsReload(
            cache,
            cutoff: cutoff,
            since: WatchComplicationReloadSchedule.load(from: defaults),
            at: now,
            background: background,
            reloadWhenShown: reloadWhenShown,
            reloads: reloads
        ) else { return false }
        WidgetCenter.shared.reloadAllTimelines()
        WatchComplicationReloadSchedule.record(cache, cutoff: cutoff, at: now, in: defaults)
        return true
    }

    func apply(_ fresh: ReadingCache, reloadWhenShown: Bool = false) {
        let now = Date.now
        let previous = cache
        let merged = previous?.mergingUpdate(fresh, now: now) ?? fresh
        let change = merged.changes(since: previous, at: now)
        cache = merged
        if WatchCacheWritePolicy.shouldWrite(
            merged: merged,
            persisted: persistedCache,
            needsValidation: WatchCacheAccess.needsValidation(in: AppGroup.defaults)
        ) {
            do {
                try WatchCacheAccess.saveValidated(merged, at: cacheURL, defaults: AppGroup.defaults,
                                                   cutoff: accountGate.signedOutAt)
                persistedCache = merged
            } catch {}
        }
        let background = WKApplication.shared().applicationState != .active
        let reloaded = reconcileComplications(for: merged, at: now, background: background, reloadWhenShown: reloadWhenShown)
        if change.shown || reloaded {
            WidgetCenter.shared.invalidateRelevance(ofKind: WatchStore.resetSoonKind)
        }
    }

    private func receivePhone(_ fresh: ReadingCache) {
        guard !fresh.isSample, fresh.v <= ReadingCache.version, WatchCacheAccess.mayReplace(cache, showsSample: showsSample) else { return }
        if synchronizeAccountCutoff() {
            let background = WKApplication.shared().applicationState != .active
            Task { await refresh(force: true, background: background) }
        }
        switch accountGate.decision(for: fresh) {
        case .apply:
            SyncHealthLog.record(.handoffReceive, .ok, in: AppGroup.defaults)
            apply(fresh)
            problem = problem?.afterPhoneData()
            if let held = pendingPhone, accountGate.accepts(held) { apply(held) }
            clearPendingPhone()
        case .hold:
            SyncHealthLog.record(.handoffReceive, .held, in: AppGroup.defaults)
            let held = pendingPhone?.mergingUpdate(fresh) ?? fresh
            guard held != pendingPhone else { return }
            pendingPhone = held
            WatchPendingHandoff.save(held, at: pendingURL)
        case .drop:
            SyncHealthLog.record(.handoffReceive, .dropped, in: AppGroup.defaults)
        }
    }

    private func applyPendingPhone() {
        guard let held = pendingPhone else { return }
        switch accountGate.decision(for: held) {
        case .apply:
            SyncHealthLog.record(.handoffReceive, .ok, in: AppGroup.defaults)
            apply(held, reloadWhenShown: true)
            problem = problem?.afterPhoneData()
            clearPendingPhone()
        case .drop:
            SyncHealthLog.record(.handoffReceive, .dropped, in: AppGroup.defaults)
            clearPendingPhone()
        case .hold:
            break
        }
    }

    private func clearPendingPhone() {
        pendingPhone = nil
        WatchPendingHandoff.clear(at: pendingURL)
    }

    @discardableResult
    private func synchronizeAccountCutoff() -> Bool {
        guard let cutoff = AppGroup.defaults.object(forKey: WatchCacheAccess.cutoffKey) as? Date,
              cutoff != accountGate.signedOutAt else { return false }
        accountGate.signOut(at: cutoff)
        cache = nil
        persistedCache = nil
        clearPendingPhone()
        return true
    }

    func accountChanged(now: Date = .now) {
        guard WatchCacheAccess.mayReplace(cache, showsSample: showsSample) else { return }
        accountRevision += 1
        accountGate.signOut(at: now)
        WatchCacheAccess.invalidate(in: AppGroup.defaults, at: now)
        cache = nil
        persistedCache = nil
        problem = nil
        link.resetContextDecoder()
        WidgetCenter.shared.reloadAllTimelines()
        WatchComplicationReloadSchedule.clear(in: AppGroup.defaults)
        WidgetCenter.shared.invalidateRelevance(ofKind: Self.resetSoonKind)
        clearPendingPhone()
        refreshGate.accountChanged()
        let background = WKApplication.shared().applicationState != .active
        Task { await refresh(force: true, background: background) }
    }

    func receiveBackgroundHandoff() async {
        await link.receiveApplicationContext()
        await settlePendingPhone()
        scheduleBackgroundRefresh()
    }

    private func settlePendingPhone() async {
        guard pendingPhone != nil, !accountGate.validated, accountGate.account == .unknown,
              WatchCacheAccess.mayReplace(cache, showsSample: showsSample) else { return }
        let revision = accountRevision
        let cutoff = currentCutoff
        let check = await TimeLimit.run(WatchHandoffAcceptance.accountCheckBudget, otherwise: RelayAccountCheck.failed) {
            await RelayReadings.accountCheck()
        }
        guard revision == accountRevision, currentCutoff == cutoff else { return }
        switch check {
        case .noAccount:
            confirmNoAccount(at: WatchHandoffAcceptance.signOutCutoff(now: .now, recordedCutoff: cutoff, held: pendingPhone))
        case .available, .failed, .unavailable:
            WatchCacheAccess.note(check, in: AppGroup.defaults)
            accountGate.note(WatchAccountKnowledge(check))
        }
        applyPendingPhone()
    }

    func openConnectOnPhone() {
        guard canOpenConnectOnPhone else { return }
        link.requestOpenConnect()
    }

    func noteBackgroundRefresh(cutShort: Bool) {
        SyncHealthLog.record(.backgroundRefresh, cutShort ? .timedOut : .ok, in: AppGroup.defaults)
    }

    func scheduleBackgroundRefresh(now: Date = .now) {
        let usual = now.addingTimeInterval(Self.backgroundInterval)
        let preferred = cache?.resetDates(after: now, through: usual).first.map { $0.addingTimeInterval(1) } ?? usual
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: preferred,
            userInfo: Self.backgroundTaskID as NSString
        ) { _ in }
    }

    #if DEBUG
    static func statesScenarioCache(now: Date = .now) -> ReadingCache {
        let day: TimeInterval = 86_400
        let hour: TimeInterval = 3600
        func makeItem(_ provider: Provider, windows: [RelayWindow], state: String = "live", message: String? = nil, checkedAgo: TimeInterval = 120, plan: String? = "Pro") -> ReadingCache.Item {
            let reading = RelayProvider(
                id: provider.rawValue,
                name: provider.displayName,
                shortName: provider.shortName,
                monogram: provider.monogram,
                tint: provider.tintHex,
                state: state,
                message: message,
                checkedAt: now.addingTimeInterval(-checkedAgo),
                fetchedAt: now.addingTimeInterval(-checkedAgo),
                plan: plan,
                primaryWindowID: windows.first?.id,
                windows: windows
            )
            return ReadingCache.Item(provider: reading, source: "Mac", history: [:], origin: .mac)
        }
        let items: [ReadingCache.Item] = [
            makeItem(.claude, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 64, resetsAt: now.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
                RelayWindow(id: "limit-opus", kind: "weekly", title: "Opus weekly", used: 100, resetsAt: now.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
                RelayWindow(id: "limit-sonnet", kind: "weekly", title: "Sonnet weekly", used: 100, resetsAt: now.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
                RelayWindow(id: "session", kind: "session", title: "Session", used: 100, resetsAt: now.addingTimeInterval(95 * 60), periodSec: 5 * hour),
            ], plan: "Max"),
            makeItem(.openai, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 78, resetsAt: now.addingTimeInterval(3 * day + 2 * hour), periodSec: 7 * day),
                RelayWindow(id: "session", kind: "session", title: "Session", used: 22, resetsAt: now.addingTimeInterval(3 * hour + 40 * 60), periodSec: 5 * hour),
            ], state: "stale", message: "Last successful check 2h ago.", checkedAgo: 2 * hour),
            makeItem(.copilot, windows: [
                RelayWindow(id: "premium_interactions", kind: "monthly", title: "Premium requests", used: 83, resetsAt: now.addingTimeInterval(8 * day), periodSec: 30 * day),
            ], state: "expired", message: Provider.copilot.descriptor.expiredHint, checkedAgo: 3 * hour, plan: "Copilot Pro"),
            makeItem(.antigravity, windows: [
                RelayWindow(id: "gemini-weekly", kind: "weekly", title: "Gemini weekly", used: 100, resetsAt: now.addingTimeInterval(2 * day), periodSec: 7 * day),
            ]),
            makeItem(.devin, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 0, resetsAt: now.addingTimeInterval(6 * day), periodSec: 7 * day),
            ]),
            makeItem(.zai, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 42, resetsAt: now.addingTimeInterval(-60), periodSec: 7 * day),
            ]),
        ]
        return ReadingCache(savedAt: now, isSample: false, items: items)
    }

    static func edgeScenarioCache(now: Date = .now) -> ReadingCache {
        let day: TimeInterval = 86_400
        let hour: TimeInterval = 3600
        func makeItem(_ provider: Provider, windows: [RelayWindow], state: String = "live", message: String? = nil, checkedAgo: TimeInterval = 120, plan: String? = "Pro") -> ReadingCache.Item {
            let reading = RelayProvider(
                id: provider.rawValue,
                name: provider.displayName,
                shortName: provider.shortName,
                monogram: provider.monogram,
                tint: provider.tintHex,
                state: state,
                message: message,
                checkedAt: now.addingTimeInterval(-checkedAgo),
                fetchedAt: now.addingTimeInterval(-checkedAgo),
                plan: plan,
                primaryWindowID: windows.first?.id,
                windows: windows
            )
            return ReadingCache.Item(provider: reading, source: "Mac", history: [:], origin: .mac)
        }
        let items: [ReadingCache.Item] = [
            makeItem(.claude, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 40, resetsAt: now.addingTimeInterval(5 * day + 5 * 60), periodSec: 7 * day),
                RelayWindow(id: "limit-opus", kind: "weekly", title: "Opus weekly", used: 60, resetsAt: now.addingTimeInterval(5 * day + 5 * 60), periodSec: 7 * day),
                RelayWindow(id: "limit-sonnet", kind: "weekly", title: "Sonnet weekly", used: 92, resetsAt: now.addingTimeInterval(2 * day + 5 * 60), periodSec: 7 * day),
            ], plan: "Max"),
            makeItem(.deepseek, windows: [
                RelayWindow(id: "balance-usd", kind: "pool", title: "Balance", used: 0, resetsAt: nil, amount: QuotaAmount(remaining: 12.4, unit: "usd"), metered: false),
            ], state: "stale", message: "Last successful check 2d ago.", checkedAgo: 2 * day, plan: nil),
            makeItem(.moonshot, windows: [
                RelayWindow(id: "balance-usd", kind: "pool", title: "Balance", used: 0, resetsAt: nil, amount: QuotaAmount(remaining: 4.5, unit: "usd"), metered: false),
            ], state: "expired", message: Provider.moonshot.descriptor.expiredHint, checkedAgo: 3 * hour, plan: nil),
        ]
        return ReadingCache(savedAt: now, isSample: false, items: items)
    }
    #endif
}

final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    var onCache: (@MainActor (ReadingCache) -> Void)?
    var onConnectAvailable: (@MainActor (Bool) -> Void)?
    var onReachability: (@MainActor (Bool) -> Void)?

    private let lock = NSLock()
    private var decoder = WatchContextDecoder()
    private var pendingDelivery: Task<Void, Never>?

    func resetContextDecoder() {
        lock.withLock { decoder.reset() }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated,
           WatchHandoff.watchWireFormat(in: session.applicationContext) != .compactZlib {
            do {
                try session.updateApplicationContext(WatchHandoff.watchCapabilitiesContext)
            } catch {
                let code = (error as NSError).code
                Self.logger.error("watch capabilities not sent: WCError \(code, privacy: .public)")
            }
        }
        deliver(session.receivedApplicationContext)
        report(reachable: session.isReachable)
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        report(reachable: session.isReachable)
    }

    private func report(reachable: Bool) {
        guard let handler = onReachability else { return }
        Task { @MainActor in handler(reachable) }
    }

    func requestOpenConnect() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage(WatchHandoff.openConnectMessage, replyHandler: { _ in }, errorHandler: { error in
            Self.logger.error("open on iPhone failed: \(String(describing: error), privacy: .public)")
        })
    }

    func refreshReadings() async -> ReadingCache? {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return nil }
        return await withCheckedContinuation { continuation in
            session.sendMessage(WatchHandoff.refreshReadingsMessage, replyHandler: { context in
                continuation.resume(returning: WatchHandoff.payload(in: context)?.cache)
            }, errorHandler: { _ in
                continuation.resume(returning: nil)
            })
        }
    }

    func receiveApplicationContext() async {
        let delivery = deliver(WCSession.default.receivedApplicationContext)
        await delivery?.value
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        _ = deliver(applicationContext)
    }

    @discardableResult
    private func deliver(_ context: [String: Any]) -> Task<Void, Never>? {
        lock.withLock {
            guard let update = decoder.decodeIfChanged(context) else { return pendingDelivery }
            let previous = pendingDelivery
            let task = Task { @MainActor in
                await previous?.value
                onConnectAvailable?(update.connectAvailable)
                if let cache = update.cache {
                    onCache?(cache)
                }
            }
            pendingDelivery = task
            return task
        }
    }

    private static let logger = Logger(subsystem: "app.tokenroom.watch", category: "phone-link")
}
