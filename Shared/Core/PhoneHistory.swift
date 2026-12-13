import Foundation

@MainActor
final class PhoneHistory {
    private let directory: URL?
    private lazy var legacy = HistoryStore(directory: directory)
    private var revisions: [String: UUID] = [:]
    private var revised: [Provider: HistoryStore] = [:]

    init(directory: URL?) {
        self.directory = directory
    }

    func use(_ revisions: [String: UUID]) {
        guard self.revisions != revisions else { return }
        for provider in Provider.allCases where self.revisions[provider.id] != revisions[provider.id] {
            revised[provider] = revisions[provider.id].map { revision in
                HistoryStore(directory: Self.cache(for: provider, revision: revision, in: directory))
            }
        }
        self.revisions = revisions
    }

    @discardableResult
    func record(_ snapshot: QuotaSnapshot, now: Date) -> Bool {
        (revised[snapshot.provider] ?? legacy).record(snapshot, now: now)
    }

    func samples(provider: Provider, window: String) -> [(date: Date, used: Double)] {
        (revised[provider] ?? legacy).samples(provider: provider, window: window)
    }

    func takePending(now: Date = .now) {
        legacy.takePending(now: now)
        for store in revised.values { store.takePending(now: now) }
    }

    @discardableResult
    func saveIfNeeded() -> Bool {
        var saved = legacy.saveIfNeeded()
        for store in revised.values {
            if !store.saveIfNeeded() { saved = false }
        }
        return saved
    }

    var weeks: [String: UsageHistory] {
        Self.combined(legacy.weeks, revisions: revisions) { provider, _ in
            revised[provider]?.weeks ?? [:]
        }
    }

    func relayHistory(for providers: [Provider]) -> RelayHistory {
        let ids = Set(providers.map(\.id))
        return RelayHistory(series: weeks.filter { key, week in
            guard let id = key.split(separator: "/").first else { return false }
            return ids.contains(String(id)) && !week.isEmpty
        })
    }

    nonisolated static func loadWithPending(from directory: URL?, now: Date, revisions: [String: UUID]) -> [String: UsageHistory] {
        combined(HistoryStore.loadWithPending(from: directory, now: now), revisions: revisions) { provider, revision in
            HistoryStore.loadWithPending(from: cache(for: provider, revision: revision, in: directory), now: now)
        }
    }

    private nonisolated static func combined(
        _ legacy: [String: UsageHistory], revisions: [String: UUID],
        load: (Provider, UUID) -> [String: UsageHistory]
    ) -> [String: UsageHistory] {
        guard !revisions.isEmpty else { return legacy }
        var result = legacy.filter { key, _ in
            guard let id = key.split(separator: "/").first else { return false }
            return revisions[String(id)] == nil
        }
        for (id, revision) in revisions {
            guard let provider = Provider(rawValue: id) else { continue }
            let prefix = RelayHistory.key(provider: id, window: "")
            for (key, week) in load(provider, revision) where key.hasPrefix(prefix) {
                result[key] = week
            }
        }
        return result
    }

    nonisolated static func queue(
        _ snapshots: [QuotaSnapshot], in directory: URL?, generation: String?, now: Date, revisions: [String: UUID]
    ) -> HistoryQueueOutcome {
        HistoryQueueRetry.widgets.queue(snapshots, in: directory, generation: generation, now: now, revisions: revisions)
    }

    private nonisolated static let folder = "phone-history"

    nonisolated static func cache(for provider: Provider, revision: UUID, in directory: URL?) -> URL? {
        guard var path = directory else { return nil }
        for component in [folder, provider.id, revision.uuidString] {
            path.appendPathComponent(component, isDirectory: true)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            } catch {
                return nil
            }
        }
        return path
    }

    func pruneRetiredCaches() {
        guard let root = directory?.appendingPathComponent(Self.folder, isDirectory: true),
              Self.directoryDate(root) != nil else { return }
        let files = FileManager.default
        for (id, active) in revisions {
            guard let provider = Provider(rawValue: id) else { continue }
            let parent = root.appendingPathComponent(provider.id, isDirectory: true)
            guard Self.directoryDate(parent) != nil,
                  let entries = try? files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { continue }
            var retired: [(url: URL, date: Date)] = []
            for entry in entries {
                guard let revision = UUID(uuidString: entry.lastPathComponent), revision != active,
                      revision.uuidString == entry.lastPathComponent,
                      let date = Self.directoryDate(entry), Self.isCache(entry, for: provider) else { continue }
                retired.append((entry, date))
            }
            for cache in retired.sorted(by: { $0.date > $1.date }).dropFirst() {
                try? files.removeItem(at: cache.url)
            }
        }
    }

    private static func isCache(_ directory: URL, for provider: Provider) -> Bool {
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil),
              !entries.isEmpty else { return false }
        for entry in entries {
            switch entry.lastPathComponent {
            case HistoryStore.fileName, "history-recovery.json", "history-write-receipt.json", "history-write-staged":
                guard isFile(entry) else { return false }
            case HistoryStore.pendingFolderName, HistoryStore.takingFolderName:
                guard directoryDate(entry) != nil,
                      let queued = try? files.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil),
                      queued.allSatisfy({ $0.lastPathComponent.hasPrefix(provider.id + "-") &&
                          ["json", HistoryStore.heldExtension].contains($0.pathExtension) && isFile($0) }) else { return false }
            default:
                return false
            }
        }
        return true
    }

    private static func isFile(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeRegular
    }

    private static func directoryDate(_ url: URL) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
        return attributes[.creationDate] as? Date
    }
}
