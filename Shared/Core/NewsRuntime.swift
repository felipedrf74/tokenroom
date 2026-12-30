import Foundation

@MainActor enum NewsRuntime {
    static let isolatedDefaults: UserDefaults = {
        let name = "TokenroomInertNewsHost"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }()
    static func isInert(launchDefaults: UserDefaults = .standard,
                        isUnitTestHost: Bool = LaunchEnvironment.isUnitTestHost) -> Bool {
        if isUnitTestHost { return true }
        #if DEBUG
        if launchDefaults.bool(forKey: "TokenroomNewsPreview") { return true }
        return ["TokenroomSnapshotNews", "TokenroomSnapshots", "TokenroomGallery", "TokenroomUsageScenario"].contains {
            launchDefaults.string(forKey: $0) != nil
        }
        #else
        return false
        #endif
    }
    static func newsStore(launchDefaults: UserDefaults = .standard,
                          isUnitTestHost: Bool = LaunchEnvironment.isUnitTestHost,
                          inertDefaults: UserDefaults? = nil,
                          initialCache: NewsCache? = nil) -> NewsStore {
        if isInert(launchDefaults: launchDefaults, isUnitTestHost: isUnitTestHost) {
            #if DEBUG
            let fixture = launchDefaults.string(forKey: "TokenroomSnapshotNews").map {
                NewsCache.load(from: URL(fileURLWithPath: $0).deletingLastPathComponent())
            }
            let targetDefaults = inertDefaults ?? isolatedDefaults
            if launchDefaults.bool(forKey: "TokenroomSnapshotFollowNone") {
                targetDefaults.set(FeedSource.catalog.map(\.id), forKey: NewsStore.Keys.knownSources)
                targetDefaults.set(Array(ModelFeed.defaultVendors), forKey: NewsStore.Keys.knownVendors)
                targetDefaults.set([String](), forKey: NewsStore.Keys.sources)
                targetDefaults.set([String](), forKey: NewsStore.Keys.vendors)
                targetDefaults.set([String](), forKey: NewsStore.Keys.voices)
                targetDefaults.set([String](), forKey: NewsStore.Keys.status)
            } else if let fixture {
                let statusIDs = NewsStatusSource.catalog.filter { fixture.items[$0.id] != nil }.map(\.id)
                if !statusIDs.isEmpty {
                    targetDefaults.set(statusIDs, forKey: NewsStore.Keys.status)
                }
            }
            #else
            let fixture: NewsCache? = nil
            let targetDefaults = inertDefaults ?? isolatedDefaults
            #endif
            return NewsStore(defaults: targetDefaults, directory: nil,
                             initialCache: fixture, fetch: { .init(cache: $0.cache, newModels: []) }, notify: { _, _, _ in })
        }
        return liveNewsStore(initialCache: initialCache)
    }
    nonisolated static var newsDirectory: URL? {
        AppGroup.containerURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }
    static func liveNewsStore(defaults: UserDefaults = AppGroup.defaults,
                              directory: URL? = newsDirectory,
                              now: Date = .now,
                              initialCache: NewsCache? = nil) -> NewsStore {
        NewsStore(defaults: defaults, directory: directory, now: now, initialCache: initialCache, newInstallVoices: NewsVoice.newInstallFollows)
    }
    static var libraryDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Tokenroom/News")
    }
    static func library() -> NewsLibrary {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "TokenroomSnapshotNews") {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(NewsLibrary.fileName).path) {
                return NewsLibrary(directory: folder, writer: { _, _ in })
            }
        }
        #endif
        return NewsLibrary(directory: isInert() ? nil : libraryDirectory)
    }
    static func skillsStore() -> SkillsStore {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "TokenroomSnapshotNews") {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            let bodies = Dictionary(uniqueKeysWithValues: SkillSort.allCases.compactMap { sort -> (String, Data)? in
                let name = sort == .trending ? "skills.json" : "skills-\(sort.rawValue).json"
                return (try? Data(contentsOf: folder.appendingPathComponent(name))).map { (sort.rawValue, $0) }
            })
            return SkillsStore(fetch: { request in
                let sort = SkillSort.allCases.first { SkillFeed.request(sort: $0).url == request.url }
                return sort.flatMap { bodies[$0.rawValue] }.map { .body($0) } ?? .unreachable
            })
        }
        #endif
        if isInert() { return SkillsStore(fetch: { _ in .unreachable }) }
        return SkillsStore(directory: libraryDirectory)
    }
}
