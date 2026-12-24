import Foundation
import OSLog
import WatchConnectivity

final class WatchLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    struct Session: @unchecked Sendable {
        var isSupported: @Sendable () -> Bool
        var activationState: @Sendable () -> WCSessionActivationState
        var isPaired: @Sendable () -> Bool
        var isWatchAppInstalled: @Sendable () -> Bool
        var applicationContext: @Sendable () -> [String: Any]
        var receivedApplicationContext: @Sendable () -> [String: Any]
        var updateApplicationContext: @Sendable ([String: Any]) throws -> Void
        var activate: @Sendable (any WCSessionDelegate) -> Void

        static let live = Session(
            isSupported: { WCSession.isSupported() },
            activationState: { WCSession.default.activationState },
            isPaired: { WCSession.default.isPaired },
            isWatchAppInstalled: { WCSession.default.isWatchAppInstalled },
            applicationContext: { WCSession.default.applicationContext },
            receivedApplicationContext: { WCSession.default.receivedApplicationContext },
            updateApplicationContext: { try WCSession.default.updateApplicationContext($0) },
            activate: {
                WCSession.default.delegate = $0
                WCSession.default.activate()
            }
        )
    }

    static let shared = WatchLink()
    static let openConnectRequest = Notification.Name("app.tokenroom.watch.openConnect")

    private let session: Session
    private let defaults: UserDefaults
    private let cacheURL: URL?
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.tokenroom.watch-link", qos: .utility)
    private var latest: ReadingCache?
    private var connectFlag = false
    private var tracker = WatchHandoffTracker()
    private var pendingCompletions: [@Sendable () -> Void] = []
    private var refreshHandler: (@MainActor @Sendable () async -> ReadingCache?)?
    var refreshReadings: (@MainActor @Sendable () async -> ReadingCache?)? {
        get { lock.withLock { refreshHandler } }
        set { lock.withLock { refreshHandler = newValue } }
    }
    static let refreshBudget: TimeInterval = 15

    init(session: Session = .live, defaults: UserDefaults = AppGroup.defaults, cacheURL: URL? = ReadingCache.defaultURL) {
        self.session = session
        self.defaults = defaults
        self.cacheURL = cacheURL
        super.init()
    }

    deinit {
        drainCompletions()
    }

    var connectAvailable: Bool {
        get { lock.withLock { connectFlag } }
        set { lock.withLock { connectFlag = newValue } }
    }

    func activate() {
        guard session.isSupported() else { return }
        session.activate(self)
    }

    func send(_ cache: ReadingCache, finished: @escaping @Sendable () -> Void = {}) {
        guard session.isSupported(), !cache.isSample, cache.v <= ReadingCache.version else { return finished() }
        queue.async {
            guard PhoneCacheAccess.accepts(cache, defaults: self.defaults, at: self.cacheURL) else {
                finished()
                return
            }
            self.latest = cache
            self.pendingCompletions.append(finished)
            self.flushOnQueue()
        }
    }

    private func drainCompletionsIfIdle() {
        guard tracker.activeReplyRefreshes == 0, !tracker.hasDeferredFlush, tracker.inFlightDigest == nil else { return }
        drainCompletions()
    }

    private func drainCompletions() {
        guard !pendingCompletions.isEmpty else { return }
        let completions = pendingCompletions
        pendingCompletions.removeAll()
        completions.forEach { $0() }
    }

    private func flushOnQueue() {
        while true {
            guard session.activationState() == .activated else {
                SyncHealthLog.record(.handoffSend, .inactive, in: defaults)
                drainCompletions()
                return
            }
            guard session.isPaired() else {
                tracker.resetDeliveryState()
                SyncHealthLog.record(.handoffSend, .notPaired, in: defaults)
                drainCompletions()
                return
            }
            guard session.isWatchAppInstalled() else {
                tracker.resetDeliveryState()
                SyncHealthLog.record(.handoffSend, .notInstalled, in: defaults)
                drainCompletions()
                return
            }
            if session.applicationContext().isEmpty {
                tracker.resetDeliveryState()
            }
            if tracker.deferFlushIfReplyInFlight() {
                return
            }
            let format = WatchHandoff.watchWireFormat(in: session.receivedApplicationContext())
            guard let prepared = currentContextOnQueue(format: format) else {
                drainCompletionsIfIdle()
                return
            }
            guard let generation = tracker.beginContextSend(prepared.digest) else {
                drainCompletionsIfIdle()
                return
            }
            var succeeded = false
            do {
                try session.updateApplicationContext(prepared.context)
                succeeded = true
                SyncHealthLog.record(.handoffSend, prepared.size, in: defaults)
            } catch {
                let code = (error as NSError).code
                Self.logger.error("handover not sent: WCError \(code, privacy: .public)")
                SyncHealthLog.record(.handoffSend, code == WCError.payloadTooLarge.rawValue ? .tooLarge : .failed, in: defaults)
            }
            let flushAgain = tracker.finishContextSend(prepared.digest, generation: generation, succeeded: succeeded)
            if !flushAgain {
                drainCompletionsIfIdle()
                return
            }
        }
    }

    private struct PreparedContext {
        var context: [String: Any]
        var size: SyncHealth.Code
        var digest: WatchHandoffDigest
    }

    private func currentContextOnQueue(checked: ReadingCache? = nil, format: WatchHandoff.WireFormat) -> PreparedContext? {
        if let latest, !PhoneCacheAccess.accepts(latest, defaults: defaults, at: cacheURL) {
            self.latest = nil
        }
        let cache = WatchHandoff.cacheToSend(retained: checked ?? latest, saved: savedReadings(),
                                             accountGeneration: PhoneCacheAccess.generation(in: defaults))
        guard let cache, PhoneCacheAccess.accepts(cache, defaults: defaults, at: cacheURL),
              let encoded = WatchHandoff.encodedReadings(cache, format: format) else { return nil }
        let size: SyncHealth.Code = encoded.isOverLimit ? .tooLarge : encoded.historyHours == nil ? .ok : .trimmed
        if size != .ok {
            Self.logger.notice("handover \(encoded.data.count, privacy: .public) bytes, history \(encoded.historyHours ?? -1, privacy: .public) h")
        } else {
            Self.logger.debug("handover \(encoded.data.count, privacy: .public) bytes")
        }
        let connect = connectAvailable
        return PreparedContext(
            context: WatchHandoff.context(readings: encoded.data, connectAvailable: connect),
            size: size,
            digest: WatchHandoffDigest(readings: encoded.data, connectAvailable: connect)
        )
    }

    private static let logger = Logger(subsystem: "app.tokenroom.ios", category: "watch-link")

    func handleIncomingMessage(_ message: [String: Any], replyHandler: @escaping @Sendable ([String: Any]) -> Void) {
        if WatchHandoff.asksToRefreshReadings(message) {
            let reply = HandoffReply(replyHandler)
            let refresh = refreshReadings
            queue.async { [weak self] in
                guard let self else {
                    reply.send([:])
                    return
                }
                let format = WatchHandoff.watchWireFormat(in: self.session.receivedApplicationContext())
                self.tracker.beginReplyRefresh()
                Task { [weak link = self] in
                    let checked = await WatchHandoff.collectForReply(budget: Self.refreshBudget) {
                        await refresh?()
                    }
                    guard let link else {
                        reply.send([:])
                        return
                    }
                    link.queue.async {
                        let prepared = link.currentContextOnQueue(checked: checked, format: format)
                        reply.send(prepared?.context ?? [:])
                        if let prepared {
                            SyncHealthLog.record(.handoffSend, prepared.size, in: link.defaults)
                        }
                        if link.tracker.finishReplyRefresh() {
                            link.flushOnQueue()
                        } else {
                            link.drainCompletionsIfIdle()
                        }
                    }
                }
            }
            return
        }
        handle(message)
        replyHandler([:])
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let reply = HandoffReply(replyHandler)
        handleIncomingMessage(message) { reply.send($0) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handle(message)
    }

    private func handle(_ message: [String: Any]) {
        guard connectAvailable, WatchHandoff.asksToOpenConnect(message) else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.openConnectRequest, object: nil)
        }
    }

    private func savedReadings() -> ReadingCache? {
        guard let cache = PhoneCacheAccess.load(at: cacheURL, defaults: defaults), !cache.isSample else { return nil }
        return cache
    }

    func triggerActivationDidComplete() {
        queue.async { self.flushOnQueue() }
    }

    func triggerWatchStateDidChange() {
        queue.async { self.flushOnQueue() }
    }

    func triggerDidReceiveApplicationContext() {
        queue.async { self.flushOnQueue() }
    }

    func triggerDidDeactivate() {
        queue.async {
            self.tracker.resetDeliveryState()
            self.session.activate(self)
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        triggerActivationDidComplete()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        triggerWatchStateDidChange()
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        triggerDidReceiveApplicationContext()
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        triggerDidDeactivate()
    }
}

private final class HandoffReply: @unchecked Sendable {
    private let callback: ([String: Any]) -> Void
    init(_ callback: @escaping ([String: Any]) -> Void) { self.callback = callback }
    func send(_ context: [String: Any]) { callback(context) }
}
