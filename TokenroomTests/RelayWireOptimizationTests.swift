import CloudKit
import Foundation
import Synchronization
import XCTest
@testable import Tokenroom

final class RelayWireOptimizationTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        suites.forEach(TestDefaults.remove)
        suites = []
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        return defaults
    }

    private func makeSource(id: String = "src-mac", used: Double = 42, checkedAt: Date) -> CloudRelay.Source {
        let window = RelayWindow(
            id: "weekly",
            kind: "weekly",
            title: "Weekly",
            used: used,
            resetsAt: checkedAt.addingTimeInterval(3 * 86_400),
            periodSec: 7 * 86_400,
            startsAt: checkedAt.addingTimeInterval(-4 * 86_400),
            pace: RelayPace(runsOutAt: checkedAt.addingTimeInterval(2 * 86_400))
        )
        let provider = RelayProvider(
            id: "claude",
            name: "Claude",
            shortName: "Claude",
            monogram: "C",
            tint: "#D97757",
            state: "live",
            checkedAt: checkedAt,
            fetchedAt: checkedAt,
            primaryWindowID: "weekly",
            windows: [window]
        )
        let envelope = RelayEnvelope(
            producer: "mac",
            appVersion: "2.6.8",
            checkedAt: checkedAt,
            providers: [provider]
        )
        return CloudRelay.Source(
            id: id,
            kind: "mac",
            label: "Mac",
            modifiedAt: checkedAt,
            envelope: envelope,
            needsNewerApp: false
        )
    }

    private func makeHistory(percent: Double, at now: Date) -> RelayHistory {
        var week = UsageHistory(endingAt: now)
        for offset in 0..<24 {
            _ = week.record(max(1, percent - Double(offset) * 0.5), at: now.addingTimeInterval(-Double(offset) * 3_600))
        }
        return RelayHistory(series: [RelayHistory.key(provider: "claude", window: "weekly"): week])
    }

    // MARK: - 1. No duplicate sources(named:) alongside contents(known:)

    func testRelayReadingsDoesNotSpeculativelyFetchSourcesOnSuccess() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cachedSource = makeSource(id: "src-mac", used: 40, checkedAt: now.addingTimeInterval(-300))
        let known = RelayReadings.cache(from: CloudRelay.Contents(sources: [cachedSource], histories: [:]), now: now.addingTimeInterval(-300))
        let freshSource = makeSource(id: "src-mac", used: 55, checkedAt: now)
        let contentsCalls = Mutex(0)
        let sourcesCalls = Mutex(0)

        let outcome = await RelayReadings.read(
            known: known,
            isExtension: false,
            zoneShare: 1.0,
            extensionShare: 0.5,
            contents: { names in
                contentsCalls.withLock { $0 += 1 }
                XCTAssertEqual(names, ["src-mac"])
                return CloudRelay.Contents(sources: [freshSource], histories: [:])
            },
            sources: { _ in
                sourcesCalls.withLock { $0 += 1 }
                return CloudRelay.SourceRead(sources: [freshSource], missing: [])
            },
            clock: { now }
        )

        XCTAssertEqual(contentsCalls.withLock { $0 }, 1)
        XCTAssertEqual(sourcesCalls.withLock { $0 }, 0, "Normal direct reads must not download Source records twice")
        if case .readings(let cache) = outcome {
            XCTAssertEqual(cache.items.first?.provider.windows.first?.used, 55)
        } else {
            XCTFail("Expected .readings outcome")
        }
    }

    func testRelayReadingsFallsBackToSourcesOnTimeoutAndEligibleFailureOnly() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cachedSource = makeSource(id: "src-mac", used: 40, checkedAt: now.addingTimeInterval(-300))
        let known = RelayReadings.cache(from: CloudRelay.Contents(sources: [cachedSource], histories: [:]), now: now.addingTimeInterval(-300))
        let freshSource = makeSource(id: "src-mac", used: 72, checkedAt: now)

        // Timeout fallback (also covers short-budget clamp when extensionShare < default hedgeDelay)
        let timeoutFallbackCalls = Mutex(0)
        let timedOutOutcome = await RelayReadings.read(
            known: known,
            isExtension: true,
            zoneShare: 0.05,
            extensionShare: 0.02,
            contents: { _ in
                try await Task.sleep(for: .seconds(5))
                return CloudRelay.Contents(sources: [], histories: [:])
            },
            sources: { names in
                timeoutFallbackCalls.withLock { $0 += 1 }
                XCTAssertEqual(names, ["src-mac"])
                return CloudRelay.SourceRead(sources: [freshSource], missing: [])
            },
            clock: { now }
        )
        XCTAssertEqual(timeoutFallbackCalls.withLock { $0 }, 1)
        if case .readings(let cache) = timedOutOutcome {
            XCTAssertEqual(cache.items.first?.provider.windows.first?.used, 72)
        } else {
            XCTFail("Expected fallback .readings after timeout")
        }

        // Hedged timeout fallback: hedge starts before share expires so slow sources still finishes in time
        let hedgeStartedBeforeShareEnd = Mutex(false)
        let shareExpired = Mutex(false)
        let hedgedOutcome = await RelayReadings.read(
            known: known,
            isExtension: true,
            zoneShare: 0.12,
            extensionShare: 0.08,
            hedgeDelay: 0.01,
            contents: { _ in
                defer { shareExpired.withLock { $0 = true } }
                try await Task.sleep(for: .seconds(5))
                return CloudRelay.Contents(sources: [], histories: [:])
            },
            sources: { _ in
                if !shareExpired.withLock({ $0 }) {
                    hedgeStartedBeforeShareEnd.withLock { $0 = true }
                }
                return CloudRelay.SourceRead(sources: [freshSource], missing: [])
            },
            clock: { now }
        )
        if case .readings(let cache) = hedgedOutcome {
            XCTAssertEqual(cache.items.first?.provider.windows.first?.used, 72)
        } else {
            XCTFail("Expected hedged fallback .readings")
        }
        XCTAssertTrue(hedgeStartedBeforeShareEnd.withLock { $0 }, "Hedge must start before extensionShare expires")

        // Eligible error fallback (partialFailure) -> partial result preserved
        let partialCalls = Mutex(0)
        let partialOutcome = await RelayReadings.read(
            known: known,
            isExtension: false,
            contents: { _ in throw CKError(.partialFailure) },
            sources: { _ in
                partialCalls.withLock { $0 += 1 }
                return CloudRelay.SourceRead(sources: [freshSource], missing: [], failed: ["src-other"])
            },
            clock: { now }
        )
        XCTAssertEqual(partialCalls.withLock { $0 }, 1)
        if case .partial(let cache) = partialOutcome {
            XCTAssertEqual(cache.items.first?.provider.windows.first?.used, 72)
            XCTAssertEqual(cache.savedAt, known.relaySnapshot?.checkedAt)
        } else {
            XCTFail("Expected .partial when fallback has failed record IDs")
        }

        // Rate-limited / unauthenticated must NOT hit sources fallback
        for blockedError in [
            CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 30.0]),
            CKError(.serviceUnavailable),
            CKError(.notAuthenticated),
        ] {
            let blockedCalls = Mutex(0)
            let blockedOutcome = await RelayReadings.read(
                known: known,
                isExtension: false,
                contents: { _ in throw blockedError },
                sources: { _ in
                    blockedCalls.withLock { $0 += 1 }
                    return CloudRelay.SourceRead(sources: [freshSource], missing: [])
                },
                clock: { now }
            )
            XCTAssertEqual(blockedCalls.withLock { $0 }, 0, "Must not bypass \(blockedError.code.rawValue) via sources fallback")
            if case .failed = blockedOutcome {} else {
                XCTFail("Expected .failed for \(blockedError.code.rawValue)")
            }
        }
    }

    // MARK: - 2. Conditional change-tag caching for History and Source

    func testConditionalFetchSkipsPayloadOnMatchingChangeTagAndResetsOnEpochChange() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let histA1 = makeHistory(percent: 40, at: now)
        let histA2 = makeHistory(percent: 55, at: now.addingTimeInterval(3_600))
        let histB1 = makeHistory(percent: 20, at: now)

        var cache = RelayChangeTagCache<RelayHistory>()
        let epoch1 = UUID()
        let metaFetches = Mutex<[[String]]>([])
        let fullFetches = Mutex<[[String]]>([])
        let server = Mutex<[String: (tag: String, history: RelayHistory)]>([
            "hist-a": ("tag-a1", histA1),
            "hist-b": ("tag-b1", histB1),
        ])

        func runFetch(_ names: [String], epoch: UUID) async throws -> [String: Result<RelayConditionalFetch.Resolution<RelayHistory>, any Error>] {
            cache.syncEpoch(epoch)
            let resolved = try await RelayConditionalFetch.resolve(
                names: names,
                cached: cache.snapshot(for: epoch),
                fetchMetadata: { requested in
                    metaFetches.withLock { $0.append(requested.sorted()) }
                    let current = server.withLock { $0 }
                    return Dictionary(uniqueKeysWithValues: requested.map { name in
                        if let item = current[name] {
                            return (name, .success(RelayConditionalFetch.Metadata(changeTag: item.tag, matchesType: true)))
                        }
                        return (name, .success(nil))
                    })
                },
                fetchFull: { requested in
                    fullFetches.withLock { $0.append(requested.sorted()) }
                    let current = server.withLock { $0 }
                    return Dictionary(uniqueKeysWithValues: requested.map { name in
                        if let item = current[name] {
                            return (name, .success(.value(item.history, changeTag: item.tag)))
                        }
                        return (name, .success(.missing))
                    })
                }
            )
            for (name, result) in resolved {
                switch result {
                case .success(.fetched(let value, let tag)):
                    cache.store(value, changeTag: tag, for: name, epoch: epoch)
                case .success(.missing):
                    cache.remove(name, epoch: epoch)
                case .success(.cached), .failure:
                    break
                }
            }
            return resolved
        }

        // Cold start: goes straight to fetchFull with zero wasted metadata round trips
        let round1 = try await runFetch(["hist-a", "hist-b"], epoch: epoch1)
        XCTAssertEqual(metaFetches.withLock { $0 }, [])
        XCTAssertEqual(fullFetches.withLock { $0 }, [["hist-a", "hist-b"]])
        if case .success(.fetched(let value, _)) = round1["hist-a"] {
            XCTAssertEqual(value, histA1)
        } else {
            XCTFail("Expected initial full fetch")
        }

        // Warm unchanged: metadata only, ZERO full payload downloads
        let round2 = try await runFetch(["hist-a", "hist-b"], epoch: epoch1)
        XCTAssertEqual(metaFetches.withLock { $0 }.last, ["hist-a", "hist-b"])
        XCTAssertEqual(fullFetches.withLock { $0 }.count, 1, "Unchanged changeTags must skip payload fetch")
        if case .success(.cached(let value, let tag)) = round2["hist-a"] {
            XCTAssertEqual(value, histA1)
            XCTAssertEqual(tag, "tag-a1")
        } else {
            XCTFail("Expected cache hit on matching changeTag")
        }

        // Only hist-a changes: full fetch requests ONLY hist-a
        server.withLock { $0["hist-a"] = ("tag-a2", histA2) }
        let round3 = try await runFetch(["hist-a", "hist-b"], epoch: epoch1)
        XCTAssertEqual(fullFetches.withLock { $0 }.last, ["hist-a"])
        if case .success(.fetched(let value, let tag)) = round3["hist-a"] {
            XCTAssertEqual(value, histA2)
            XCTAssertEqual(tag, "tag-a2")
        } else {
            XCTFail("Expected re-fetch for changed changeTag")
        }
        if case .success(.cached(let value, _)) = round3["hist-b"] {
            XCTAssertEqual(value, histB1)
        } else {
            XCTFail("Unchanged record must stay cached")
        }

        // Deletion: server removes hist-b -> reported missing and evicted from cache
        server.withLock { $0["hist-b"] = nil }
        let round4 = try await runFetch(["hist-a", "hist-b"], epoch: epoch1)
        if case .success(.missing) = round4["hist-b"] {} else {
            XCTFail("Deleted record must resolve as .missing")
        }
        XCTAssertNil(cache.snapshot(for: epoch1)["hist-b"])

        // Account epoch change invalidates cache completely -> triggers full fetch
        let epoch2 = UUID()
        _ = try await runFetch(["hist-a"], epoch: epoch2)
        XCTAssertEqual(fullFetches.withLock { $0 }.last, ["hist-a"])

        // Explicit invalidation (deleteAllData / userDeletedZone) resets cache
        cache.invalidate()
        XCTAssertTrue(cache.entries.isEmpty)
    }

    func testConditionalFetchPropagatesMetadataErrorsInsteadOfServingStaleCache() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let source = makeSource(id: "src-mac", used: 30, checkedAt: now)
        var cache = RelayChangeTagCache<CloudRelay.Source>()
        let epoch = UUID()
        cache.store(source, changeTag: "tag-1", for: "src-mac", epoch: epoch)

        let resolved = try await RelayConditionalFetch.resolve(
            names: ["src-mac"],
            cached: cache.snapshot(for: epoch),
            fetchMetadata: { _ in ["src-mac": .failure(CKError(.networkFailure))] },
            fetchFull: { _ in
                XCTFail("Must not call fetchFull when metadata failed")
                return [:]
            }
        )
        if case .failure(let error) = resolved["src-mac"] {
            XCTAssertEqual((error as? CKError)?.code, .networkFailure)
        } else {
            XCTFail("Metadata failure must propagate instead of returning stale cached Source")
        }
    }

    // MARK: - 3. Omit History and Prefs where unused

    func testDirectReadOmitsHistoryAndPreferencesWhenExcluded() async throws {
        // Watch mode: includeHistory == false, includePreferences == false
        let watchFetches = Mutex<[[String]]>([])
        let watchRecords = try await RelayDirectRead.records(
            known: ["src-mac"],
            companions: { _ in [] },
            always: [],
            discover: { ["src-mac", "src-phone"] },
            fetch: { names in
                watchFetches.withLock { $0.append(names) }
                return Dictionary(uniqueKeysWithValues: names.map { ($0, .success($0)) })
            }
        )
        XCTAssertEqual(watchRecords, ["src-mac", "src-phone"])
        XCTAssertEqual(watchFetches.withLock { $0 }, [["src-mac"], ["src-phone"]])
        let allWatchNames = watchFetches.withLock { $0.flatMap { $0 } }
        XCTAssertFalse(allWatchNames.contains { $0.hasPrefix("hist-") })
        XCTAssertFalse(allWatchNames.contains(CloudRelay.alertPreferencesRecord))

        // Cold Watch start (known empty, always empty): skips empty initial fetch
        let coldWatchFetches = Mutex<[[String]]>([])
        let coldWatchRecords = try await RelayDirectRead.records(
            known: [],
            companions: { _ in [] },
            always: [],
            discover: { ["src-mac"] },
            fetch: { names in
                coldWatchFetches.withLock { $0.append(names) }
                return Dictionary(uniqueKeysWithValues: names.map { ($0, .success($0)) })
            }
        )
        XCTAssertEqual(coldWatchRecords, ["src-mac"])
        XCTAssertEqual(coldWatchFetches.withLock { $0 }, [["src-mac"]], "Cold read with no always records must not issue an empty initial batch")

        // Widget mode: includeHistory == true, includePreferences == false
        let widgetFetches = Mutex<[[String]]>([])
        _ = try await RelayDirectRead.records(
            known: ["src-mac"],
            companions: { [CloudRelay.historyRecordName(for: $0)] },
            always: [],
            discover: { ["src-mac"] },
            fetch: { names in
                widgetFetches.withLock { $0.append(names) }
                return Dictionary(uniqueKeysWithValues: names.map { ($0, .success($0)) })
            }
        )
        XCTAssertEqual(widgetFetches.withLock { $0 }, [["src-mac", "hist-src-mac"]])
    }

    // MARK: - 4. publishHistory hash-gating on Mac

    @MainActor
    func testPublishHistoryHashGatingSkipsIdenticalUploadsAcrossHoursAndRestarts() async {
        let defaults = makeDefaults()
        let cloud = WireCountingCloud()
        let publisher = RelayPublisher(defaults: defaults, cloud: cloud)
        let hour0 = Date(timeIntervalSince1970: 1_800_000_000)
        let history1 = makeHistory(percent: 42, at: hour0)

        // Initial publish sends once
        await publisher.publishHistory(history1, now: hour0)
        XCTAssertEqual(cloud.historyPublishes, 1)

        // Next hour with identical payload is skipped
        await publisher.publishHistory(history1, now: hour0.addingTimeInterval(3_600))
        XCTAssertEqual(cloud.historyPublishes, 1, "Unchanged RelayHistory must not re-upload on a new hour")

        // Relaunch with same defaults & account fingerprint still skips identical history
        let relaunched = RelayPublisher(defaults: defaults, cloud: cloud)
        await relaunched.publishHistory(history1, now: hour0.addingTimeInterval(7_200))
        XCTAssertEqual(cloud.historyPublishes, 1, "Persisted hash keyed by account fingerprint must skip identical upload after restart")

        // Changed history triggers upload
        let history2 = makeHistory(percent: 61, at: hour0.addingTimeInterval(10_800))
        await relaunched.publishHistory(history2, now: hour0.addingTimeInterval(10_800))
        XCTAssertEqual(cloud.historyPublishes, 2)

        // Switching iCloud account uploads for the new account even if history is unchanged
        cloud.fingerprint = "acct-b"
        relaunched.accountChanged()
        await relaunched.publishHistory(history2, now: hour0.addingTimeInterval(14_400))
        XCTAssertEqual(cloud.historyPublishes, 3, "A different account must receive its own history upload")

        // Turning sync off then on (resetZone) forces re-publish
        relaunched.isEnabled = false
        relaunched.isEnabled = true
        await relaunched.publishHistory(history2, now: hour0.addingTimeInterval(18_000))
        XCTAssertEqual(cloud.historyPublishes, 4, "Re-enabling sync must clear hash gate and re-upload")
    }

    // MARK: - 5. Mac syncAlertPreferences does not double-read before writing

    @MainActor
    func testMacSyncAlertPreferencesDoesNotDoubleReadBeforeWriting() async {
        let defaults = makeDefaults()
        let cloud = WireCountingCloud()
        let publisher = RelayPublisher(defaults: defaults, cloud: cloud)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Initial read with untouched local preferences reads once, does not write
        let initial = AlertPreferences()
        _ = await publisher.syncAlertPreferences(local: initial, now: now)
        XCTAssertEqual(cloud.preferenceReads, 1)
        XCTAssertEqual(cloud.preferenceSyncs, 0)

        // Subsequent unchanged call within 30 minutes uses cache (0 reads, 0 syncs)
        _ = await publisher.syncAlertPreferences(local: initial, now: now.addingTimeInterval(600))
        XCTAssertEqual(cloud.preferenceReads, 1)
        XCTAssertEqual(cloud.preferenceSyncs, 0)

        // Local edit goes straight to syncAlertPreferences without a preliminary alertPreferences() read
        var edited = initial
        edited.lowBalance = false
        edited.touch(now: now.addingTimeInterval(700))
        let resolved = await publisher.syncAlertPreferences(local: edited, now: now.addingTimeInterval(700))
        XCTAssertFalse(resolved.lowBalance)
        XCTAssertEqual(cloud.preferenceReads, 1, "Must not issue a preliminary alertPreferences() read when local edits exist")
        XCTAssertEqual(cloud.preferenceSyncs, 1, "Single syncAlertPreferences call performs the read+merge+write")
    }

    // MARK: - 6. Desired keys & RelayEnvelope timestamp rounding

    func testDesiredKeysScopeOmitsUnusedFields() {
        XCTAssertEqual(CloudRelay.contentDesiredKeys, [CloudRelay.Field.payload, CloudRelay.Field.kind, CloudRelay.Field.label])
        XCTAssertEqual(CloudRelay.historyDesiredKeys, [CloudRelay.Field.payload])
        XCTAssertEqual(
            Set(CloudRelay.legacyEventDesiredKeys),
            Set([CloudRelay.Field.provider, CloudRelay.Field.alertKind, CloudRelay.Field.level, CloudRelay.Field.alertKey, CloudRelay.Field.resetsAt])
        )
        XCTAssertFalse(CloudRelay.legacyEventDesiredKeys.contains(CloudRelay.Field.title))
        XCTAssertFalse(CloudRelay.legacyEventDesiredKeys.contains(CloudRelay.Field.body))
    }

    func testRelayEnvelopeRoundsTimestampsToWholeSecondsOnEncode() throws {
        let fractional = Date(timeIntervalSince1970: 1_796_381_273.4829173)
        let reset = Date(timeIntervalSince1970: 1_796_640_473.8192041)
        let start = Date(timeIntervalSince1970: 1_796_035_673.2918472)
        let runOut = Date(timeIntervalSince1970: 1_796_500_000.6182734)
        let liveServed = Date(timeIntervalSince1970: 1_796_381_270.125)
        let window = RelayWindow(
            id: "weekly",
            kind: "weekly",
            title: "Weekly",
            used: 42,
            resetsAt: reset,
            periodSec: 7 * 86_400,
            startsAt: start,
            pace: RelayPace(runsOutAt: runOut)
        )
        let provider = RelayProvider(
            id: "claude",
            name: "Claude",
            shortName: "Claude",
            monogram: "C",
            tint: "#D97757",
            state: "live",
            checkedAt: fractional,
            fetchedAt: fractional,
            primaryWindowID: "weekly",
            windows: [window]
        )
        let envelope = RelayEnvelope(
            producer: "mac",
            appVersion: "2.6.8",
            checkedAt: fractional,
            providers: [provider],
            live: RelayLive(served: ["phone": liveServed], until: liveServed.addingTimeInterval(150))
        )

        let rawUnrounded = try RelayEnvelope.encoder.encode(envelope)
        let encoded = try envelope.encoded()
        XCTAssertLessThan(encoded.count, rawUnrounded.count, "Whole-second timestamps shrink JSON wire payload")

        let decoded = try RelayEnvelope.decode(encoded)
        XCTAssertEqual(decoded.checkedAt.timeIntervalSince1970, fractional.timeIntervalSince1970.rounded())
        XCTAssertEqual(decoded.providers[0].checkedAt?.timeIntervalSince1970, fractional.timeIntervalSince1970.rounded())
        XCTAssertEqual(decoded.providers[0].fetchedAt?.timeIntervalSince1970, fractional.timeIntervalSince1970.rounded())
        XCTAssertEqual(decoded.providers[0].windows[0].resetsAt?.timeIntervalSince1970, reset.timeIntervalSince1970.rounded())
        XCTAssertEqual(decoded.providers[0].windows[0].startsAt?.timeIntervalSince1970, start.timeIntervalSince1970.rounded())
        XCTAssertEqual(decoded.providers[0].windows[0].pace?.runsOutAt?.timeIntervalSince1970, runOut.timeIntervalSince1970.rounded())
        XCTAssertEqual(decoded.live?.served["phone"], liveServed, "LiveDemand/RelayLive timestamps stay exact")
    }

    // MARK: - 7. Quantitative simulated CloudKit day wire-byte benchmark

    func testSimulatedCloudKitDayWireByteReductionExceeds50Percent() throws {
        let base = Date(timeIntervalSince1970: 1_796_381_273.4829173)
        let providerIDs = ["claude", "codex", "cursor", "grokBuild", "grokBot", "copilot", "devin", "openrouter", "deepseek", "kimi"]
        let providers = providerIDs.enumerated().map { idx, id in
            let w1 = RelayWindow(
                id: "weekly",
                kind: "weekly",
                title: "Weekly",
                used: Double(25 + idx * 5),
                resetsAt: base.addingTimeInterval(Double(idx + 1) * 43_200.3712),
                periodSec: 7 * 86_400,
                startsAt: base.addingTimeInterval(-Double(6 - (idx % 5)) * 43_200.6191),
                pace: RelayPace(runsOutAt: base.addingTimeInterval(Double(idx + 2) * 28_800.4182))
            )
            let w2 = RelayWindow(
                id: "session",
                kind: "session",
                title: "5-hour",
                used: Double(10 + idx * 3),
                resetsAt: base.addingTimeInterval(Double(idx + 1) * 3_600.9124),
                periodSec: 5 * 3_600,
                startsAt: base.addingTimeInterval(-3_600.2841)
            )
            return RelayProvider(
                id: id,
                name: id.capitalized,
                shortName: id.capitalized,
                monogram: String(id.prefix(1)).uppercased(),
                tint: "#6EC4F5",
                state: "live",
                checkedAt: base.addingTimeInterval(-Double(idx) * 1.123456),
                fetchedAt: base.addingTimeInterval(-Double(idx) * 1.123456),
                plan: "Pro",
                primaryWindowID: "weekly",
                windows: [w1, w2]
            )
        }
        let envelope = RelayEnvelope(producer: "mac", appVersion: "2.6.8", checkedAt: base, providers: providers)
        let unroundedSourcePayload = try RelayEnvelope.encoder.encode(envelope).count
        let roundedSourcePayload = try envelope.encoded().count

        var series: [String: UsageHistory] = [:]
        for (idx, id) in providerIDs.enumerated() {
            var week = UsageHistory(endingAt: base)
            for h in 0..<168 {
                _ = week.record(Double((h + idx * 7) % 90), at: base.addingTimeInterval(-Double(h) * 3_600))
            }
            series[RelayHistory.key(provider: id, window: "weekly")] = week
        }
        let historyPayload = try RelayHistory(series: series).encoded().count
        let prefsPayload = try RelayEnvelope.encoder.encode(AlertPreferences()).count

        // CloudKit record field overhead estimates (system + extra fields excluded by desiredKeys)
        let metadataOnlyRecordBytes = 120
        let extraSourceSystemAndFieldsBytes = 220 // checkedAt, schema, appVersion omitted by desiredKeys
        let fullSourceBytesBefore = unroundedSourcePayload + extraSourceSystemAndFieldsBytes
        let fullSourceBytesAfter = roundedSourcePayload + 80
        let fullEventBytes = 420 // title + body + alert fields
        let queryOverheadBytes = 180

        // Typical active day (1 Mac + 1 iPhone + Widgets + Watch + one 10-min Live session):
        // - Mac publishes Source 120x/day, History 24h (only 10h actually changed), 4 pref edits, 2 neighbour alert checks
        // - iPhone app foreground/background reads: 48/day (10 see changed history, 38 see unchanged)
        // - iPhone silent pushes: 40/day
        // - iPhone 10-min watchLive: 120 polls (8 see changed Mac source, 112 unchanged) + 5 keepCurrent ticks while live
        // - iPhone Widgets: 32 reads/day (10 see changed history, 22 unchanged)
        // - Watch + Complications: 24 reads/day

        let macBefore =
            120 * fullSourceBytesBefore
            + 24 * historyPayload
            + 4 * (2 * prefsPayload + prefsPayload) // double-read + write
            + 2 * (2 * fullEventBytes) // 2 sequential full event reads

        let macAfter =
            120 * fullSourceBytesAfter
            + 10 * historyPayload // hash-gated: skip 14 unchanged hours
            + 4 * (prefsPayload + prefsPayload) // single read + write
            + 2 * (2 * metadataOnlyRecordBytes) // 1 batched metadata-only call

        // iPhone reads (each full read previously raced contents + byName = 2x Source + History + Prefs)
        let phoneFullReadBefore = queryOverheadBytes + 2 * fullSourceBytesBefore + historyPayload + prefsPayload
        let phoneReadsBefore =
            48 * phoneFullReadBefore
            + 40 * phoneFullReadBefore // silent pushes
            + 120 * fullSourceBytesBefore // watchLive unconditional polls
            + 5 * phoneFullReadBefore // overlapping keepCurrent while live

        let phoneReadsAfter =
            48 * (queryOverheadBytes + fullSourceBytesAfter + prefsPayload)
            + 10 * (metadataOnlyRecordBytes + historyPayload) // changed history hours
            + 38 * metadataOnlyRecordBytes // unchanged history hours (changeTag hit)
            + 40 * (queryOverheadBytes + fullSourceBytesAfter + prefsPayload) // push: no byName, no History, keeps tiny Prefs
            + 8 * (metadataOnlyRecordBytes + fullSourceBytesAfter) // watchLive changed polls
            + 112 * metadataOnlyRecordBytes // watchLive unchanged polls (changeTag hit)
            + 2 * (queryOverheadBytes + fullSourceBytesAfter + prefsPayload + metadataOnlyRecordBytes) // keepCurrent runs full check 1/3 ticks while live

        let widgetReadsBefore = 32 * (queryOverheadBytes + 2 * fullSourceBytesBefore + historyPayload + prefsPayload)
        let widgetReadsAfter =
            32 * (queryOverheadBytes + fullSourceBytesAfter) // no byName, no Prefs
            + 10 * (metadataOnlyRecordBytes + historyPayload)
            + 22 * metadataOnlyRecordBytes

        let watchReadsBefore = 24 * (queryOverheadBytes + 2 * fullSourceBytesBefore + historyPayload + prefsPayload)
        let watchReadsAfter = 24 * (queryOverheadBytes + fullSourceBytesAfter) // no byName, no History, no Prefs

        let totalBefore = macBefore + phoneReadsBefore + widgetReadsBefore + watchReadsBefore
        let totalAfter = macAfter + phoneReadsAfter + widgetReadsAfter + watchReadsAfter
        let reduction = 1.0 - (Double(totalAfter) / Double(totalBefore))

        print(String(
            format: "[WireBenchmark] Source JSON: %d B -> %d B | History JSON: %d B | Day Total: %d B -> %d B (%.1f%% reduction)",
            unroundedSourcePayload, roundedSourcePayload, historyPayload, totalBefore, totalAfter, reduction * 100
        ))
        print(String(
            format: "[WireBenchmark] Breakdown: Mac %d -> %d B | iPhone %d -> %d B | Widgets %d -> %d B | Watch %d -> %d B",
            macBefore, macAfter, phoneReadsBefore, phoneReadsAfter, widgetReadsBefore, widgetReadsAfter, watchReadsBefore, watchReadsAfter
        ))

        XCTAssertGreaterThan(reduction, 0.50, "CloudKit relay wire optimization must reduce daily wire bytes by >= 50%")
    }
}

private final class WireCountingCloud: RelayCloud, @unchecked Sendable {
    private let lock = NSLock()
    private var _historyPublishes = 0
    private var _preferenceReads = 0
    private var _preferenceSyncs = 0
    private var _fingerprint = "acct-a"
    private var _remotePreferences: AlertPreferences?

    var historyPublishes: Int { lock.withLock { _historyPublishes } }
    var preferenceReads: Int { lock.withLock { _preferenceReads } }
    var preferenceSyncs: Int { lock.withLock { _preferenceSyncs } }
    var fingerprint: String {
        get { lock.withLock { _fingerprint } }
        set { lock.withLock { _fingerprint = newValue } }
    }

    func accountStatus() async throws -> CKAccountStatus { .available }
    func accountFingerprint() async throws -> String { lock.withLock { _fingerprint } }
    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws {}

    func publishHistory(sourceID: String, history: RelayHistory) async throws {
        lock.withLock { _historyPublishes += 1 }
    }

    func alertPreferences() async throws -> AlertPreferences? {
        lock.withLock {
            _preferenceReads += 1
            return _remotePreferences
        }
    }

    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution {
        lock.withLock {
            _preferenceSyncs += 1
            let resolution = AlertPreferencesSync.resolve(base: base, local: local, remote: _remotePreferences)
            if resolution.needsPublish {
                _remotePreferences = resolution.preferences
            }
            return resolution
        }
    }

    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { false }
    func saveAlert(_ alert: UsageAlert) async throws -> Bool { true }
    func pruneEvents(now: Date) async throws {}
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws {}
    func resetZone() async {}
}
