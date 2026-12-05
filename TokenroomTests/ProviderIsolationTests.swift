import Foundation
import Synchronization
import XCTest
@testable import Tokenroom

/// P0 Invariant #2 (AGENTS.md): A missing, expired, rate-limited, unreachable, parsing, or hanging
/// adapter for any provider must never blank, hide, corrupt, or stall the remaining providers.
final class ProviderIsolationTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach(TestDefaults.remove)
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        suites = []
        folders = []
        super.tearDown()
    }

    private func makeDefaults(enabled: [Provider]) -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        defaults.set(enabled.map(\.rawValue), forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue), forKey: "knownProviders")
        return defaults
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func liveSnapshot(_ provider: Provider, used: Double, now: Date) throws -> QuotaSnapshot {
        let window = QuotaWindow(
            id: "weekly",
            kind: .weekly,
            title: "Weekly",
            usedPercent: used,
            resetsAt: now.addingTimeInterval(3 * 86_400),
            windowSeconds: 7 * 86_400
        )
        return try QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: now, planLabel: "Pro")
    }

    private struct ScriptedClient: ProviderClient {
        let provider: Provider
        let fetchBudget: TimeInterval
        let handler: @Sendable () async -> Result<QuotaSnapshot, ProviderError>

        init(provider: Provider, fetchBudget: TimeInterval = 5, handler: @escaping @Sendable () async -> Result<QuotaSnapshot, ProviderError>) {
            self.provider = provider
            self.fetchBudget = fetchBudget
            self.handler = handler
        }

        func fetch() async -> Result<QuotaSnapshot, ProviderError> {
            await handler()
        }
    }

    @MainActor
    func testAllNineteenProvidersIsolateMixedFaultsAndCorruptCacheWithoutBlankingHealthyProviders() async throws {
        let all = Provider.allCases
        XCTAssertEqual(all.count, 19, "Fault-isolation matrix must cover every provider in the catalog")

        let now = Date()
        let folder = try makeFolder()
        let cache = SnapshotCache(directory: folder)
        let cloud = DemandCloud()
        let defaults = makeDefaults(enabled: all)

        // Seed snapshots.json with a corrupt sibling entry alongside a valid entry to ensure lenient decode.
        let seeded = try liveSnapshot(all[0], used: 22, now: now.addingTimeInterval(-300))
        cache.save([all[0]: seeded])
        let cacheFile = folder.appendingPathComponent("snapshots.json")
        let seededBytes = try Data(contentsOf: cacheFile)
        var rawJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: seededBytes) as? [String: Any])
        rawJSON["unknown-future-provider"] = ["corrupt": true]
        let mixedBytes = try JSONSerialization.data(withJSONObject: rawJSON)
        try mixedBytes.write(to: cacheFile, options: .atomic)

        let failures: [ProviderError] = [
            .signedOut("Sign in"),
            .expired("Session expired"),
            .rateLimited(until: now.addingTimeInterval(120)),
            .unreachable,
            .parse,
            .notEntitled("No active plan"),
        ]

        var expectedLive: [Provider: Double] = [:]
        var clients: [any ProviderClient] = []
        for (index, provider) in all.enumerated() {
            if index == all.count - 1 {
                // Hanging client with tight per-provider budget must time out without blocking the other 18.
                clients.append(ScriptedClient(provider: provider, fetchBudget: 0.05) {
                    try? await Task.sleep(for: .seconds(5))
                    return .failure(.unreachable)
                })
            } else if index.isMultiple(of: 2) {
                let used = Double(15 + index * 3)
                expectedLive[provider] = used
                let snap = try liveSnapshot(provider, used: used, now: now)
                clients.append(ScriptedClient(provider: provider) { .success(snap) })
            } else {
                let err = failures[(index / 2) % failures.count]
                clients.append(ScriptedClient(provider: provider) { .failure(err) })
            }
        }

        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: clients,
            cache: cache,
            relay: RelayPublisher(defaults: defaults, cloud: cloud)
        )
        defer { store.stop() }

        // Corrupt sibling entry in snapshots.json must not discard the valid cached entry before refresh.
        XCTAssertEqual(store.statuses[all[0]]?.snapshot?.usedPercent ?? -1, 22, accuracy: 0.01, "Corrupt sibling JSON must not blank valid cached provider")

        let started = ContinuousClock.now
        await store.refresh(force: true)
        let elapsed = ContinuousClock.now - started
        XCTAssertLessThan(elapsed, .seconds(2), "Hanging 19th provider must be bounded by fetchBudget rather than stalling the refresh")
        if case .unreachable = store.statuses[all[all.count - 1]] {} else {
            XCTFail("Hanging provider should resolve to .unreachable after its fetchBudget expires, got \(String(describing: store.statuses[all[all.count - 1]]))")
        }

        // Every healthy provider must be live with its exact reading.
        for (provider, used) in expectedLive {
            guard case .live(let snapshot) = store.statuses[provider] else {
                XCTFail("Healthy provider \(provider.rawValue) was blanked or degraded: \(String(describing: store.statuses[provider]))")
                continue
            }
            XCTAssertEqual(snapshot.usedPercent, used, accuracy: 0.01, "Healthy reading for \(provider.rawValue) must stay intact")
        }

        // Menu meters must include every healthy provider and never drop them due to failing siblings.
        let meterIDs = Set(store.menuMeters.map(\.provider))
        for provider in expectedLive.keys {
            XCTAssertTrue(meterIDs.contains(provider), "Healthy provider \(provider.rawValue) disappeared from menuMeters")
        }

        // SnapshotCache must have persisted every healthy reading cleanly.
        let reloaded = SnapshotCache(directory: folder).load()
        for (provider, used) in expectedLive {
            XCTAssertEqual(reloaded[provider]?.usedPercent ?? -1, used, accuracy: 0.01, "SnapshotCache lost \(provider.rawValue)")
        }

        // RelayEnvelope must contain every healthy provider as live.
        let envelope = store.relayEnvelope(at: now)
        let relayedByID = Dictionary(uniqueKeysWithValues: envelope.providers.map { ($0.id, $0) })
        for (provider, used) in expectedLive {
            XCTAssertEqual(relayedByID[provider.rawValue]?.state, "live", "Relay dropped \(provider.rawValue)")
            XCTAssertEqual(relayedByID[provider.rawValue]?.windows.first?.used ?? -1, used, accuracy: 0.01)
        }
    }
}
