import Foundation

/// Shared by the iPhone app, widgets, and Watch handoff. Old cache files stay quarantined after
/// an account change even if clearing the file fails or an old widget writes its result late.
enum PhoneCacheAccess {
    static let generationKey = "phoneCacheAccountGeneration"

    static func generation(in defaults: UserDefaults) -> String? {
        defaults.string(forKey: generationKey)
    }

    static func invalidate(in defaults: UserDefaults) {
        defaults.set(UUID().uuidString, forKey: generationKey)
    }

    static func accepts(_ cache: ReadingCache, defaults: UserDefaults) -> Bool {
        cache.accountGeneration == generation(in: defaults)
    }

    static func load(at url: URL?, defaults: UserDefaults) -> ReadingCache? {
        guard let url, let cache = ReadingCache.load(from: url), accepts(cache, defaults: defaults) else { return nil }
        return cache
    }

    @discardableResult
    static func save(_ cache: ReadingCache, at url: URL?, defaults: UserDefaults, generation: String?) throws -> Bool {
        guard generation == self.generation(in: defaults), let url else { return false }
        var cache = cache
        cache.accountGeneration = generation
        cache.localSource?.accountGeneration = generation
        try cache.save(to: url)
        // A late writer can leave a file, but that file's old generation is never accepted.
        return generation == self.generation(in: defaults)
    }

    static func commit(_ cache: ReadingCache, at url: URL?, defaults: UserDefaults, generation: String?,
                       now: Date = .now) throws -> ReadingCache? {
        guard let url else { return nil }
        return try CacheFileLock.withLock(beside: url) {
            guard generation == self.generation(in: defaults) else { return nil }
            var incoming = cache
            incoming.accountGeneration = generation
            incoming.localSource?.accountGeneration = generation
            let merged = load(at: url, defaults: defaults)?.mergingUpdate(incoming, now: now) ?? incoming
            guard try save(merged, at: url, defaults: defaults, generation: generation) else { return nil }
            return merged
        }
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
            guard Date.now < deadline else { throw Busy() }
            usleep(10_000)
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
