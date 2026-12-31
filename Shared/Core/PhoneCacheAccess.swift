import Foundation

enum PhoneCacheAccess {
    static let generationKey = "phoneCacheAccountGeneration"

    static func generation(in defaults: UserDefaults) -> String? {
        defaults.string(forKey: generationKey)
    }

    static func invalidate(in defaults: UserDefaults) {
        defaults.set(UUID().uuidString, forKey: generationKey)
    }

    static func markSignedOut(in defaults: UserDefaults) {
        let previous = generation(in: defaults)
        if previous?.hasPrefix("signed-out:") != true {
            defaults.set("signed-out:" + (previous ?? "initial"), forKey: generationKey)
        }
    }

    static func markAvailable(in defaults: UserDefaults, expecting generation: String?) -> String? {
        if generation?.hasPrefix("signed-out:") == true, generation == self.generation(in: defaults) {
            invalidate(in: defaults)
            return self.generation(in: defaults)
        }
        return generation
    }

    static func accepts(_ cache: ReadingCache, defaults: UserDefaults, at url: URL? = nil) -> Bool {
        guard cache.accountGeneration == generation(in: defaults) else { return false }
        guard let url else { return true }
        return (try? PhoneCredentials.load(at: url)) == PhoneCredentials(revisions: cache.credentialRevisions ?? [:])
    }

    static func load(at url: URL?, defaults: UserDefaults) -> ReadingCache? {
        guard let url, let cache = ReadingCache.load(from: url),
              let credentials = try? PhoneCredentials.load(at: url),
              accepts(cache, defaults: defaults) else { return nil }
        return credentials.filtered(cache, sourceID: defaults.string(forKey: "relaySourceID"))
    }

    static func withCurrentCredentials<T>(
        _ expected: PhoneCredentials,
        at url: URL?,
        wait: TimeInterval = CacheFileLock.wait,
        onLockAttempt: (() -> Void)? = nil,
        _ body: () throws -> T
    ) throws -> T? {
        guard expected.pending.isEmpty else { return nil }
        guard let url else { return try body() }
        onLockAttempt?()
        return try CacheFileLock.withLock(beside: url, wait: wait) {
            guard try PhoneCredentials.load(at: url) == expected else { return nil }
            return try body()
        }
    }

    static func resolveWidgetCacheHit(
        _ cached: ReadingCache,
        at url: URL?,
        defaults: UserDefaults,
        retry: HistoryQueueRetry = .widgets,
        queueDirectory: URL?,
        now: Date,
        onLockAttempt: (() -> Void)? = nil
    ) -> WidgetRefreshResult {
        if !retry.hasPending {
            guard accepts(cached, defaults: defaults, at: url) else {
                let visible = load(at: url, defaults: defaults)?.applyingLocalBudgetReferences(in: defaults)
                return WidgetRefreshResult(cache: visible, retryAt: now)
            }
            return WidgetRefreshResult(cache: cached)
        }
        let credentials = PhoneCredentials(revisions: cached.credentialRevisions ?? [:])
        let waiting: HistoryQueueOutcome? = try? withCurrentCredentials(credentials, at: url, onLockAttempt: onLockAttempt) {
            guard cached.accountGeneration == generation(in: defaults) else { throw CacheFileLock.Busy() }
            return retry.queue([], in: queueDirectory, generation: cached.accountGeneration, now: now,
                               revisions: credentials.revisions)
        }
        guard let waiting, accepts(cached, defaults: defaults, at: url) else {
            let visible = load(at: url, defaults: defaults)?.applyingLocalBudgetReferences(in: defaults)
            return WidgetRefreshResult(cache: visible, retryAt: now)
        }
        return WidgetRefreshResult(cache: cached, retryAt: waiting.retryDate(after: nil, now: now))
    }

    @discardableResult
    static func save(_ cache: ReadingCache, at url: URL?, defaults: UserDefaults, generation: String?) throws -> Bool {
        try write(cache, at: url, defaults: defaults, generation: generation, mergeAt: nil) != nil
    }

    static func commit(_ cache: ReadingCache, at url: URL?, defaults: UserDefaults, generation: String?,
                       now: Date = .now, wait: TimeInterval = CacheFileLock.wait) throws -> ReadingCache? {
        try write(cache, at: url, defaults: defaults, generation: generation, mergeAt: now, wait: wait)
    }

    private static func write(_ cache: ReadingCache, at url: URL?, defaults: UserDefaults,
                              generation: String?, mergeAt now: Date?, wait: TimeInterval = CacheFileLock.wait) throws -> ReadingCache? {
        guard let url else { return nil }
        let credentials = PhoneCredentials(revisions: cache.credentialRevisions ?? [:])
        return try withCurrentCredentials(credentials, at: url, wait: wait) { () -> ReadingCache? in
            guard generation == self.generation(in: defaults) else { return nil }
            let sourceID = defaults.string(forKey: "relaySourceID")
            var incoming = credentials.filtered(cache, sourceID: sourceID)
            incoming.accountGeneration = generation
            incoming.localSource?.accountGeneration = generation
            if let now, let saved = ReadingCache.load(from: url), saved.accountGeneration == generation {
                let previous = credentials.filtered(saved, sourceID: sourceID)
                incoming = credentials.filtered(previous.mergingUpdate(incoming, now: now), sourceID: sourceID)
            }
            guard generation == self.generation(in: defaults) else { return nil }
            try incoming.save(to: url)
            return generation == self.generation(in: defaults) ? incoming : nil
        } ?? nil
    }
}

enum CacheFileLock {
    static let wait: TimeInterval = 0.3

    struct Busy: Error {}

    static func withLock<T>(beside url: URL, wait: TimeInterval = CacheFileLock.wait, _ body: () throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(url.lastPathComponent + ".lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        let deadline = Date.now.addingTimeInterval(wait)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard wait > 0, Date.now < deadline else { throw Busy() }
            usleep(10_000)
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
