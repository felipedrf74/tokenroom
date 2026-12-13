import Foundation
import OSLog
import WatchConnectivity

final class WatchLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchLink()
    static let readingsKey = WatchHandoff.readingsKey
    static let openConnectRequest = Notification.Name("app.tokenroom.watch.openConnect")

    private let lock = NSLock()
    private var latest: ReadingCache?
    private var connectFlag = false
    private var tracker = WatchHandoffTracker()
    private var refreshHandler: (@MainActor @Sendable () async -> ReadingCache?)?
    var refreshReadings: (@MainActor @Sendable () async -> ReadingCache?)? {
        get { lock.withLock { refreshHandler } }
        set { lock.withLock { refreshHandler = newValue } }
    }
    static let refreshBudget: TimeInterval = 15

    var connectAvailable: Bool {
        get { lock.withLock { connectFlag } }
        set { lock.withLock { connectFlag = newValue } }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ cache: ReadingCache) {
        guard WCSession.isSupported(), !cache.isSample, cache.v <= ReadingCache.version,
              PhoneCacheAccess.accepts(cache, defaults: AppGroup.defaults, at: ReadingCache.defaultURL) else { return }
        lock.withLock { latest = cache }
        flush()
    }

    private func flush() {
        while true {
            let session = WCSession.default
            let defaults = AppGroup.defaults
            guard session.activationState == .activated else {
                SyncHealthLog.record(.handoffSend, .inactive, in: defaults)
                return
            }
            guard session.isPaired else {
                lock.withLock { tracker.resetDeliveryState() }
                SyncHealthLog.record(.handoffSend, .notPaired, in: defaults)
                return
            }
            guard session.isWatchAppInstalled else {
                lock.withLock { tracker.resetDeliveryState() }
                SyncHealthLog.record(.handoffSend, .notInstalled, in: defaults)
                return
            }
            if session.applicationContext.isEmpty {
                lock.withLock { tracker.resetDeliveryState() }
            }
            if lock.withLock({ tracker.deferFlushIfReplyInFlight() }) {
                return
            }
            let format = WatchHandoff.watchWireFormat(in: session.receivedApplicationContext)
            guard let prepared = currentContext(format: format) else { return }
            guard let generation = lock.withLock({ tracker.beginContextSend(prepared.digest) }) else { return }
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
            let flushAgain = lock.withLock {
                tracker.finishContextSend(prepared.digest, generation: generation, succeeded: succeeded)
            }
            if !flushAgain { return }
        }
    }

    private struct PreparedContext {
        var context: [String: Any]
        var size: SyncHealth.Code
        var digest: WatchHandoffDigest
    }

    private func currentContext(checked: ReadingCache? = nil, format: WatchHandoff.WireFormat) -> PreparedContext? {
        let defaults = AppGroup.defaults
        let retained = lock.withLock { () -> ReadingCache? in
            if let latest, !PhoneCacheAccess.accepts(latest, defaults: defaults, at: ReadingCache.defaultURL) { self.latest = nil }
            return latest
        }
        let cache = WatchHandoff.cacheToSend(retained: checked ?? retained, saved: Self.savedReadings(),
                                             accountGeneration: PhoneCacheAccess.generation(in: defaults))
        guard let cache, PhoneCacheAccess.accepts(cache, defaults: defaults, at: ReadingCache.defaultURL),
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

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if WatchHandoff.asksToRefreshReadings(message) {
            let reply = HandoffReply(replyHandler)
            let refresh = refreshReadings
            let format = WatchHandoff.watchWireFormat(in: session.receivedApplicationContext)
            lock.withLock { tracker.beginReplyRefresh() }
            Task { [weak self] in
                defer {
                    if let self {
                        let shouldFlush = self.lock.withLock {
                            self.tracker.finishReplyRefresh()
                        }
                        if shouldFlush { self.flush() }
                    }
                }
                let checked = await WatchHandoff.collectForReply(budget: Self.refreshBudget) {
                    await refresh?()
                }
                let prepared = self?.currentContext(checked: checked, format: format)
                reply.send(prepared?.context ?? [:])
                if let prepared {
                    SyncHealthLog.record(.handoffSend, prepared.size, in: AppGroup.defaults)
                }
            }
            return
        }
        handle(message)
        replyHandler([:])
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

    private static func savedReadings() -> ReadingCache? {
        guard let cache = PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults), !cache.isSample else { return nil }
        return cache
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        flush()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        flush()
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        flush()
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        lock.withLock { tracker.resetDeliveryState() }
        session.activate()
    }
}

private final class HandoffReply: @unchecked Sendable {
    private let callback: ([String: Any]) -> Void
    init(_ callback: @escaping ([String: Any]) -> Void) { self.callback = callback }
    func send(_ context: [String: Any]) { callback(context) }
}
