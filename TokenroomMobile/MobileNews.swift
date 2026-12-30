import Foundation
import Observation

@Observable
@MainActor
final class MobileNews {
    struct Reader {
        let store: NewsStore
        let library: NewsLibrary
        let skills: SkillsStore
    }

    static let unseenKey = "newsUnseenCount"

    private(set) var store: NewsStore?
    private(set) var reader: Reader?
    private var savedUnseen: Int
    @ObservationIgnored private var loading: Task<NewsStore, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let readCache: @Sendable () async -> NewsCache?
    @ObservationIgnored private let makeStore: @MainActor (NewsCache?) -> NewsStore
    @ObservationIgnored private let makeLibrary: @MainActor () -> NewsLibrary
    @ObservationIgnored private let makeSkills: @MainActor () -> SkillsStore

    init(
        defaults: UserDefaults? = nil,
        readCache: (@Sendable () async -> NewsCache?)? = nil,
        makeStore: @escaping @MainActor (NewsCache?) -> NewsStore = { NewsRuntime.newsStore(initialCache: $0) },
        makeLibrary: @escaping @MainActor () -> NewsLibrary = { NewsRuntime.library() },
        makeSkills: @escaping @MainActor () -> SkillsStore = { NewsRuntime.skillsStore() }
    ) {
        let isInert = NewsRuntime.isInert()
        let defaults = defaults ?? (isInert ? NewsRuntime.isolatedDefaults : AppGroup.defaults)
        self.defaults = defaults
        self.readCache = readCache ?? { isInert ? nil : await Self.savedCache() }
        self.makeStore = makeStore
        self.makeLibrary = makeLibrary
        self.makeSkills = makeSkills
        savedUnseen = defaults.integer(forKey: Self.unseenKey)
    }

    var unseenCount: Int { store?.unseenCount ?? savedUnseen }

    func load() async -> NewsStore {
        if let store { return store }
        let task = loading ?? Task {
            let made = makeStore(await readCache())
            store = made
            loading = nil
            rememberUnseen()
            return made
        }
        loading = task
        return await task.value
    }

    func openReader() async {
        let store = await load()
        if reader == nil { reader = Reader(store: store, library: makeLibrary(), skills: makeSkills()) }
    }

    func rememberUnseen(_ observedCount: Int? = nil) {
        guard let store else { return }
        let count = observedCount ?? store.unseenCount
        if count != savedUnseen {
            savedUnseen = count
            defaults.set(count, forKey: Self.unseenKey)
        }
    }

    @concurrent nonisolated private static func savedCache() async -> NewsCache {
        NewsCache.load(from: NewsRuntime.newsDirectory)
    }
}
