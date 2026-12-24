#if DEBUG
import CloudKit
import Foundation
import Security
import Synchronization

@MainActor
enum UsageScenario {
    static let argument = "TokenroomUsageScenario"
    static let suiteName = "TokenroomUsageScenario"

    static func name(in launchDefaults: UserDefaults = .standard) -> String? {
        launchDefaults.string(forKey: argument).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var isActive: Bool { name() != nil }

    static func store(named name: String, launchDefaults: UserDefaults, launch: Date = .now) -> MobileStore {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(name != "first-run", forKey: MobileStore.Keys.onboarded)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("usage-scenario", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = Script(name: name, launch: launch)
        let signsIn = ["first-run", "no-plans"].contains(name)
        let store = MobileStore(
            defaults: defaults, containerIdentifier: nil, keys: inertKeys, directory: directory,
            connectOnIPhone: signsIn, notificationScheduler: { _ in }, claimAlert: { _, _ in .unasked },
            allowsExternalEffects: true, platformEffects: .inert, launchDefaults: launchDefaults,
            sessions: signsIn ? PhoneSessionStore(accessGroup: "inert", servicePrefix: "app.tokenroom.usage-scenario.", recoveryService: "app.tokenroom.usage-scenario.recovery", keychain: inertKeychain, receiptDirectory: directory) : nil,
            relayReads: script.reads
        )
        store.liveRefreshInterval = 15
        return store
    }

    private static let inertKeychain = KeychainOperations(
        copy: { _ in (errSecItemNotFound, nil) }, add: { _ in errSecInteractionNotAllowed },
        update: { _, _ in errSecInteractionNotAllowed }, delete: { _ in errSecItemNotFound })
    private static let inertKeys = APIKeyStore(servicePrefix: "app.tokenroom.usage-scenario.", keychain: inertKeychain)

    final class Demands: Sendable {
        private let state = Mutex<(demand: LiveDemand, first: Date?)>((LiveDemand(), nil))

        func write(_ change: @Sendable (LiveDemand) -> LiveDemand) {
            state.withLock { state in
                state.demand = change(state.demand)
                if state.first == nil { state.first = state.demand.viewers.values.map(\.requestedAt).min() }
            }
        }

        var current: LiveDemand { state.withLock { $0.demand } }
        var firstAsked: Date? { state.withLock { $0.first } }
    }

    struct Script: Sendable {
        var name: String
        var launch: Date
        var demands = Demands()

        static let pollWait: TimeInterval = 4
        static let fastCheck: TimeInterval = 6
        static let slowCheck: TimeInterval = 10

        static let recoveryAt: TimeInterval = 45
        static let resetAt: TimeInterval = 30

        var reads: MobileRelayReads {
            let script = self
            return MobileRelayReads(
                accountStatus: { .available },
                contents: { try script.contents(at: .now) },
                sources: { _ in
                    let contents = try script.contents(at: .now)
                    return CloudRelay.SourceRead(sources: contents.sources, missing: [])
                },
                requestLive: { viewer, requestedAt, until in
                    script.demands.write { $0.requesting(viewer, requestedAt: requestedAt, until: until, now: .now) }
                },
                releaseLive: { viewer, requestedAt in
                    script.demands.write { $0.releasing(viewer, requestedAt: requestedAt, now: .now) }
                }
            )
        }

        func contents(at now: Date) throws -> CloudRelay.Contents {
            let elapsed = now.timeIntervalSince(launch)
            switch name {
            case "silent-mac":
                let seen = launch.addingTimeInterval(-3 * 3600)
                return contents(mac: seen, providers: [
                    provider(.claude, session: 42, weekly: 61, checked: seen),
                    provider(.openai, session: 18, weekly: 77, checked: seen),
                ])
            case "live", "old-mac", "asleep":
                return liveContents(at: now)
            case "first-run", "no-plans":
                return CloudRelay.Contents(sources: [], histories: [:])
            case "one", "four", "every", "tight", "calm", "stale", "expired", "names", "mixed":
                return presentation(at: launch)
            case "offline":
                if elapsed < Self.recoveryAt { throw CKError(.networkUnavailable) }
                return contents(mac: now, providers: [
                    provider(.claude, session: 48, weekly: 62, checked: now),
                    provider(.openai, session: 20, weekly: 77, checked: now),
                ])
            default:
                let recovered = elapsed >= Self.recoveryAt
                let claudeChecked = recovered ? launch.addingTimeInterval(Self.recoveryAt) : launch.addingTimeInterval(-3600 + 20)
                let macSeen = recovered ? launch.addingTimeInterval(Self.recoveryAt) : launch.addingTimeInterval(-120)
                return contents(mac: macSeen, providers: [
                    provider(.claude, session: recovered ? 48 : 42, weekly: 62, checked: claudeChecked),
                    provider(.openai, session: 22, weekly: 78, checked: launch.addingTimeInterval(-120),
                             sessionResetsAt: launch.addingTimeInterval(Self.resetAt)),
                    provider(.grok, session: nil, weekly: 23, checked: launch.addingTimeInterval(-20 * 60)),
                ])
            }
        }

        private func presentation(at now: Date) -> CloudRelay.Contents {
            let checked = now.addingTimeInterval(-90)
            func plan(_ plan: Provider, _ weekly: Double, _ session: Double? = nil, checked: Date = checked) -> RelayProvider {
                provider(plan, session: session, weekly: weekly, checked: checked)
            }
            switch name {
            case "one":
                return contents(mac: checked, providers: [plan(.claude, 38, 12)])
            case "four":
                return contents(mac: checked, providers: [plan(.claude, 86, 40), plan(.openai, 34, 22), plan(.cursor, 12), plan(.copilot, 61)])
            case "every":
                let levels: [Double] = [100, 94, 88, 83, 72, 61, 55, 48, 40, 33, 27, 21, 16, 12, 9, 6, 4, 2, 0]
                return contents(mac: checked, providers: zip(Provider.allCases, levels).enumerated().map { index, pair in
                    plan(pair.0, pair.1, index % 2 == 0 ? pair.1 / 2 : nil)
                })
            case "tight":
                return contents(mac: checked, providers: [
                    plan(.claude, 100, 30), plan(.openai, 97, 91), plan(.cursor, 92), plan(.copilot, 88), plan(.devin, 81),
                ])
            case "stale":
                let old = now.addingTimeInterval(-5 * 3600)
                return contents(mac: old, providers: [
                    plan(.claude, 86, 40, checked: old), plan(.openai, 34, 22, checked: old), plan(.cursor, 12, checked: old),
                ])
            case "expired":
                return contents(mac: checked, providers: [
                    plan(.claude, 38, 12),
                    RelayProvider(provider: .openai, status: .expired("Session expired. Sign in to Codex again.", cached: nil), checkedAt: checked),
                    RelayProvider(provider: .copilot, status: .signedOut("Sign in to Copilot on your Mac."), checkedAt: checked),
                ])
            case "names":
                var long = plan(.claude, 91, 40)
                long.name = "Anthropic Enterprise Workspace"
                long.windows[0].title = "Weekly for the largest reasoning models"
                var ready = plan(.openai, 34, 22)
                ready.name = "OpenAI Business Workspace"
                ready.windows[0].title = "Weekly for the largest reasoning models"
                return contents(mac: checked, providers: [long, ready, plan(.anthropicOrg, 20)])
            case "mixed":
                let mac = contents(mac: checked, providers: [plan(.claude, 86, 40), plan(.openai, 34, 22)])
                let envelope = RelayEnvelope(producer: "iphone", appVersion: TokenroomIdentity.version, checkedAt: checked,
                                             providers: [plan(.cursor, 12), plan(.copilot, 61, checked: now.addingTimeInterval(-40 * 60))])
                let phone = CloudRelay.Source(id: "src-scenario-phone", kind: "iphone", label: "iPhone", modifiedAt: checked,
                                              envelope: envelope, needsNewerApp: false)
                return CloudRelay.Contents(sources: mac.sources + [phone], histories: [:])
            default:
                return contents(mac: checked, providers: [plan(.claude, 38, 12), plan(.openai, 24, 9), plan(.cursor, 7), plan(.copilot, 45), plan(.devin, 30)])
            }
        }

        private func liveContents(at now: Date) -> CloudRelay.Contents {
            let seen = launch.addingTimeInterval(-6 * 60)
            let claudeChecked = launch.addingTimeInterval(-7 * 60)
            let openaiChecked = launch.addingTimeInterval(-9 * 60)
            let asks = demands.current.viewers
            guard name == "live", let asked = demands.firstAsked, now >= asked.addingTimeInterval(Self.pollWait) else {
                return contents(mac: seen, providers: [
                    provider(.claude, session: 42, weekly: 61, checked: claudeChecked),
                    provider(.openai, session: 22, weekly: 78, checked: openaiChecked),
                ], live: name == "old-mac" ? nil : RelayLive())
            }
            let answeredAt = asked.addingTimeInterval(Self.pollWait)
            let fast = asked.addingTimeInterval(Self.fastCheck)
            let slow = asked.addingTimeInterval(Self.slowCheck)
            let served = Dictionary(asks.compactMap { id, viewer in viewer.requestedAt <= now.addingTimeInterval(-Self.pollWait) ? (id, viewer.requestedAt) : nil },
                                    uniquingKeysWith: { first, _ in first })
            let until = asks.values.map(\.until).max()
            let openai = now >= fast ? provider(.openai, session: 31, weekly: 79, checked: fast) : provider(.openai, session: 22, weekly: 78, checked: openaiChecked)
            let claude = now >= slow ? provider(.claude, session: 49, weekly: 62, checked: slow) : provider(.claude, session: 42, weekly: 61, checked: claudeChecked)
            let sent = now >= slow ? slow : now >= fast ? fast : answeredAt
            return contents(mac: sent, providers: [claude, openai], live: RelayLive(served: served, until: until))
        }

        private func contents(mac seen: Date, providers: [RelayProvider], live: RelayLive? = nil) -> CloudRelay.Contents {
            let envelope = RelayEnvelope(producer: "mac", appVersion: TokenroomIdentity.version, checkedAt: seen, providers: providers, live: live)
            let source = CloudRelay.Source(id: "src-scenario-mac", kind: "mac", label: "Mac", modifiedAt: seen,
                                           envelope: envelope, needsNewerApp: false)
            return CloudRelay.Contents(sources: [source], histories: [:])
        }

        private func provider(_ provider: Provider, session: Double?, weekly: Double, checked: Date,
                              sessionResetsAt: Date? = nil) -> RelayProvider {
            let hour: TimeInterval = 3600
            var windows = [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: weekly,
                                       resetsAt: launch.addingTimeInterval(3 * 86_400), windowSeconds: 7 * 86_400)]
            if let session {
                windows.append(QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: session,
                                           resetsAt: sessionResetsAt ?? launch.addingTimeInterval(2 * hour), windowSeconds: 5 * hour))
            }
            let snapshot = try! QuotaSnapshot.headlined(by: windows, provider: provider, fetchedAt: checked, planLabel: nil)
            return RelayProvider(provider: provider, status: .live(snapshot), checkedAt: checked)
        }
    }
}
#endif
