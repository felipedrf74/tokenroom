import CoreServices
import Foundation

final class UsageActivityWatcher: @unchecked Sendable {
    struct Route: Sendable {
        var folder: URL
        var provider: Provider
    }

    private let routes: [(watch: String, prefixes: [String], provider: Provider)]
    private let latency: CFTimeInterval
    private let onActivity: @Sendable (Set<Provider>, [String]) -> Void
    private let queue = DispatchQueue(label: "app.tokenroom.activity")
    private var stream: FSEventStreamRef?

    init(routes: [Route], latency: CFTimeInterval = 0.3, onActivity: @escaping @Sendable (Set<Provider>, [String]) -> Void) {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        self.routes = routes.compactMap { route in
            let target = route.folder.standardizedFileURL
            var ancestor = target
            var rest: [String] = []
            while !FileManager.default.fileExists(atPath: ancestor.path) {
                rest.insert(ancestor.lastPathComponent, at: 0)
                ancestor = ancestor.deletingLastPathComponent()
                if ancestor.path == home || ancestor.path == "/" { return nil }
            }
            guard ancestor.path != home else { return nil }
            let real = Self.realPath(ancestor.path) ?? ancestor.path
            let realTarget = rest.reduce(real) { $0 + "/" + $1 }
            return (real, Array(Set([target.path, realTarget])), route.provider)
        }
        self.latency = latency
        self.onActivity = onActivity
    }

    var isWatching: Bool { queue.sync { stream != nil } }

    var watched: [String] { routes.map { $0.watch + "|" + $0.prefixes.sorted().joined(separator: ",") }.sorted() }

    private static func realPath(_ path: String) -> String? {
        realpath(path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        }
    }

    func start() {
        queue.sync {
            guard stream == nil, !routes.isEmpty else { return }
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                               retain: nil, release: nil, copyDescription: nil)
            let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<UsageActivityWatcher>.fromOpaque(info).takeUnretainedValue()
                let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                watcher.handle(Array(list.prefix(count)))
            }
            let paths = Array(Set(routes.map(\.watch))) as CFArray
            let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
            guard let created = FSEventStreamCreate(nil, callback, &context, paths,
                                                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
            FSEventStreamSetDispatchQueue(created, queue)
            guard FSEventStreamStart(created) else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
                return
            }
            stream = created
        }
    }

    func stop() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func handle(_ paths: [String]) {
        var providers = Set<Provider>()
        var matched: [String] = []
        for path in paths {
            for route in routes where route.prefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                providers.insert(route.provider)
                matched.append(path)
            }
        }
        if !providers.isEmpty { onActivity(providers, matched) }
    }
}
