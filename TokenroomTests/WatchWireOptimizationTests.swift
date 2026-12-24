import Compression
import XCTest
@testable import Tokenroom

final class WatchWireOptimizationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeFixture(macCount: Int, includePhoneInRelay: Bool = true) -> ReadingCache {
        let hourStart = UsageHistory.hourStart(now)
        let items = Provider.allCases.enumerated().map { index, key -> ReadingCache.Item in
            let isBalance = key.category == .apiBalance
            let windows: [RelayWindow]
            if isBalance {
                windows = [
                    RelayWindow(
                        id: "balance",
                        kind: "pool",
                        title: "Balance",
                        used: 0,
                        resetsAt: nil,
                        amount: QuotaAmount(used: 18.5, limit: 100, remaining: 81.5, unit: "usd"),
                        metered: false
                    )
                ]
            } else {
                windows = [
                    RelayWindow(
                        id: "session",
                        kind: "session",
                        title: "5-hour",
                        used: Double((30 + index * 3) % 90),
                        resetsAt: now.addingTimeInterval(2 * 3_600),
                        periodSec: 5 * 3_600,
                        startsAt: now.addingTimeInterval(-3 * 3_600),
                        pace: RelayPace(runsOutAt: now.addingTimeInterval(4 * 3_600))
                    ),
                    RelayWindow(
                        id: "weekly",
                        kind: "weekly",
                        title: "Weekly",
                        used: Double((45 + index * 2) % 95),
                        resetsAt: now.addingTimeInterval(3 * 86_400),
                        periodSec: 7 * 86_400,
                        startsAt: now.addingTimeInterval(-4 * 86_400),
                        amount: QuotaAmount(used: 61.25, limit: 100, remaining: 38.75, unit: "usd")
                    ),
                    RelayWindow(
                        id: "weekly-model",
                        kind: "weekly",
                        title: "Weekly · model",
                        used: Double((12 + index) % 80),
                        resetsAt: now.addingTimeInterval(3 * 86_400),
                        periodSec: 7 * 86_400,
                        startsAt: now.addingTimeInterval(-4 * 86_400)
                    ),
                ]
            }
            let provider = RelayProvider(
                id: key.rawValue,
                name: key.displayName,
                shortName: key.shortName,
                monogram: "XY",
                tint: "#123456",
                state: "live",
                message: nil,
                checkedAt: now,
                fetchedAt: now,
                plan: "Pro",
                primaryWindowID: windows.first?.id,
                windows: windows
            )
            var history: [String: UsageHistory] = [:]
            for window in windows {
                var week = UsageHistory(endingAt: now)
                for hour in 0..<UsageHistory.capacity {
                    let date = week.start.addingTimeInterval(Double(hour) * UsageHistory.step)
                    let value = min(99.0, Double(hour) * 0.45 + Double((index + window.id.count) % 10))
                    week.record(value, at: date)
                    if isBalance {
                        week.recordAmount(Double(10_000 - hour * 13) / 100, unit: "usd", at: date)
                    }
                }
                _ = week.recordResetTime(now.addingTimeInterval(-86_400), at: hourStart)
                history[window.id] = week
            }
            return ReadingCache.Item(provider: provider, source: "Mac", history: history, origin: .mac, sourceID: "mac-1")
        }

        let live = RelayLive(answers: true, served: ["phone-1": now], until: now.addingTimeInterval(150))
        var sources: [ReadingCache.SourceSnapshot] = []
        for macIndex in 1...macCount {
            let macProviders = items.map { item -> RelayProvider in
                var provider = item.provider
                if macIndex > 1 {
                    provider.checkedAt = now.addingTimeInterval(-Double(macIndex) * 90)
                    provider.fetchedAt = provider.checkedAt
                }
                return provider
            }
            let envelope = RelayEnvelope(
                producer: "mac",
                appVersion: "2.6.8",
                checkedAt: now.addingTimeInterval(-Double(macIndex - 1) * 90),
                providers: macProviders,
                live: live
            )
            let source = RelayMerge.Source(id: "mac-\(macIndex)", label: "Mac \(macIndex)", envelope: envelope, kind: .mac)
            sources.append(ReadingCache.SourceSnapshot(source))
        }

        let phoneEnvelope = RelayEnvelope(
            producer: "iphone",
            appVersion: "1.3.11",
            checkedAt: now,
            providers: Array(items.prefix(5).map(\.provider))
        )
        let phoneSource = ReadingCache.SourceSnapshot(
            RelayMerge.Source(id: "phone-1", label: "This iPhone", envelope: phoneEnvelope, kind: .thisPhone)
        )
        if includePhoneInRelay {
            sources.append(phoneSource)
        }

        var cache = ReadingCache(
            savedAt: now,
            isSample: false,
            items: items,
            accountGeneration: "gen-test-1",
            relaySnapshot: .init(checkedAt: now, sources: sources, removed: ["old-mac": now.addingTimeInterval(-3_600)]),
            localSource: phoneSource,
            cloudReadAt: now
        )
        cache.v = ReadingCache.version
        return cache
    }

    private func legacyEncodedReadings(_ cache: ReadingCache, limit: Int = WatchHandoff.payloadLimit) throws -> Data {
        let whole = try RelayEnvelope.encoder.encode(cache)
        if whole.count <= limit { return whole }
        var last = whole
        for hours in [48, 24, 0] {
            let data = try RelayEnvelope.encoder.encode(cache.trimmingHistory(toLast: hours))
            last = data
            if data.count <= limit { return data }
        }
        return last
    }

    private func plistWireBytes(readings: Data, connectAvailable: Bool = true) throws -> Int {
        let context = WatchHandoff.context(readings: readings, connectAvailable: connectAvailable)
        let plist = try PropertyListSerialization.data(fromPropertyList: context, format: .binary, options: 0)
        return plist.count
    }

    func testCompressedRoundTripPreservesMembershipAndWatchPace() throws {
        let cache = makeFixture(macCount: 1)
        let encoded = try XCTUnwrap(WatchHandoff.encodedReadings(cache))
        XCTAssertTrue(encoded.data.starts(with: WatchHandoff.compressedMagic))
        XCTAssertFalse(encoded.isOverLimit)
        XCTAssertNil(encoded.historyHours)

        let context = WatchHandoff.context(readings: encoded.data, connectAvailable: true)
        let payload = try XCTUnwrap(WatchHandoff.payload(in: context))
        XCTAssertTrue(payload.connectAvailable)

        let decoded = payload.cache
        XCTAssertEqual(decoded.v, cache.v)
        XCTAssertEqual(decoded.savedAt, cache.savedAt)
        XCTAssertEqual(decoded.accountGeneration, cache.accountGeneration)
        XCTAssertEqual(decoded.cloudReadAt, cache.cloudReadAt)
        XCTAssertEqual(decoded.items.map(\.id), cache.items.map(\.id))
        XCTAssertEqual(decoded.items.map(\.provider), cache.items.map(\.provider))
        XCTAssertEqual(decoded.items.map(\.source), cache.items.map(\.source))
        XCTAssertEqual(decoded.items.map(\.origin), cache.items.map(\.origin))
        XCTAssertEqual(decoded.items.map(\.sourceID), cache.items.map(\.sourceID))
        XCTAssertEqual(decoded.localSource, cache.localSource)
        XCTAssertEqual(decoded.relaySnapshot, cache.relaySnapshot)

        for (original, restored) in zip(cache.items, decoded.items) {
            XCTAssertEqual(
                restored.provider.leadWindow(now: now, history: restored.history)?.id,
                original.provider.leadWindow(now: now, history: original.history)?.id,
                "Lead window matches for \(original.id)"
            )
            for window in original.provider.windows where window.isMetered {
                XCTAssertEqual(
                    UsageRanking.pace(for: window, isStale: false, history: restored.history[window.id], now: now),
                    UsageRanking.pace(for: window, isStale: false, history: original.history[window.id], now: now),
                    "Live pace matches for \(original.id)/\(window.id)"
                )
                let later = now.addingTimeInterval(2 * 3_600)
                XCTAssertEqual(
                    UsageRanking.pace(for: window, isStale: true, history: restored.history[window.id], now: later),
                    UsageRanking.pace(for: window, isStale: true, history: original.history[window.id], now: later),
                    "Stale pace matches for \(original.id)/\(window.id)"
                )
                if window.pace != nil {
                    XCTAssertNil(restored.history[window.id], "Windows with measured pace do not need wire history")
                }
            }
            for (_, week) in restored.history {
                XCTAssertNil(week.amounts)
                XCTAssertNil(week.amountUnit)
                XCTAssertNil(week.amountCheckedAt)
                XCTAssertNil(week.resets)
                XCTAssertNil(week.windowResetsAt)
                XCTAssertLessThanOrEqual(week.used.count, WatchHandoff.paceHistoryHours)
            }
            if original.provider.windows.allSatisfy({ !$0.isMetered }) {
                XCTAssertTrue(restored.history.isEmpty, "Non-metered balance providers omit unused history")
            }
        }
    }

    func testLocalSourceDeduplicationPreservesAccountGenerationVariants() throws {
        var matching = makeFixture(macCount: 1, includePhoneInRelay: true)
        matching.localSource?.accountGeneration = "gen-local"
        let encodedMatching = try XCTUnwrap(WatchHandoff.encodedReadings(matching))
        let decodedMatching = try XCTUnwrap(WatchHandoff.decodeReadings(encodedMatching.data))
        XCTAssertEqual(decodedMatching.localSource, matching.localSource)
        XCTAssertEqual(decodedMatching.relaySnapshot, matching.relaySnapshot)

        var relayGenOnly = makeFixture(macCount: 1, includePhoneInRelay: true)
        if let index = relayGenOnly.relaySnapshot?.sources.firstIndex(where: { $0.id == "phone-1" }) {
            relayGenOnly.relaySnapshot?.sources[index].accountGeneration = "gen-relay"
        }
        relayGenOnly.localSource?.accountGeneration = nil
        let encodedRelayGen = try XCTUnwrap(WatchHandoff.encodedReadings(relayGenOnly))
        let decodedRelayGen = try XCTUnwrap(WatchHandoff.decodeReadings(encodedRelayGen.data))
        XCTAssertEqual(decodedRelayGen.localSource, relayGenOnly.localSource)
        XCTAssertEqual(decodedRelayGen.relaySnapshot, relayGenOnly.relaySnapshot)

        let separate = makeFixture(macCount: 1, includePhoneInRelay: false)
        let encodedSeparate = try XCTUnwrap(WatchHandoff.encodedReadings(separate))
        let decodedSeparate = try XCTUnwrap(WatchHandoff.decodeReadings(encodedSeparate.data))
        XCTAssertEqual(decodedSeparate.localSource, separate.localSource)
        XCTAssertEqual(decodedSeparate.relaySnapshot, separate.relaySnapshot)
    }

    func testLegacyUncompressedJSONPayloadStillDecodesCleanly() throws {
        let cache = makeFixture(macCount: 1)
        let legacyJSON = try RelayEnvelope.encoder.encode(cache)
        XCTAssertEqual(legacyJSON.first, 0x7B, "Legacy payload begins with '{'")
        XCTAssertFalse(legacyJSON.starts(with: WatchHandoff.compressedMagic))

        let context = WatchHandoff.context(readings: legacyJSON, connectAvailable: true)
        let payload = try XCTUnwrap(WatchHandoff.payload(in: context))
        XCTAssertEqual(payload.cache, cache)
        XCTAssertTrue(payload.connectAvailable)

        var sample = cache
        sample.isSample = true
        let sampleJSON = try RelayEnvelope.encoder.encode(sample)
        XCTAssertNil(WatchHandoff.payload(in: WatchHandoff.context(readings: sampleJSON, connectAvailable: false)))
    }

    func testMalformedAndOversizedCompressedPayloadsFailSafely() throws {
        XCTAssertNil(WatchHandoff.decodeReadings(Data()))
        XCTAssertNil(WatchHandoff.decodeReadings(WatchHandoff.compressedMagic))
        XCTAssertNil(WatchHandoff.decodeReadings(WatchHandoff.compressedMagic + Data([0xFF, 0xFE, 0xFD, 0x00])))

        let cache = makeFixture(macCount: 1)
        let valid = try XCTUnwrap(WatchHandoff.encodedReadings(cache)).data
        let truncated = valid.prefix(valid.count / 2)
        XCTAssertNil(WatchHandoff.decodeReadings(Data(truncated)), "Truncated deflate stream must be rejected")
        var corrupted = valid
        corrupted[corrupted.count / 2] ^= 0xFF
        XCTAssertNil(WatchHandoff.decodeReadings(corrupted), "Corrupted deflate stream must be rejected")

        let oversizedPlain = Data(repeating: 0x41, count: WatchHandoff.maxDecompressedBytes + 64 * 1024)
        let oversizedCompressed = try (oversizedPlain as NSData).compressed(using: .zlib) as Data
        XCTAssertLessThan(oversizedCompressed.count, WatchHandoff.payloadLimit, "Bomb fits under 48 KB on the wire")
        XCTAssertNil(
            WatchHandoff.decodeReadings(WatchHandoff.compressedMagic + oversizedCompressed),
            "Decompression must abort safely above maxDecompressedBytes"
        )

        let outOfBoundsJSON = Data("""
            {"isSample":false,"items":[{"provider":9,"source":"Mac"}],"providers":[],"savedAt":1800000000,"v":1}
            """.utf8)
        let outOfBoundsCompressed = try (outOfBoundsJSON as NSData).compressed(using: .zlib) as Data
        XCTAssertNil(
            WatchHandoff.decodeReadings(WatchHandoff.compressedMagic + outOfBoundsCompressed),
            "Out-of-bounds provider index must be rejected"
        )

        var sample = cache
        sample.isSample = true
        let sampleEncoded = try XCTUnwrap(WatchHandoff.encodedReadings(sample))
        XCTAssertNil(WatchHandoff.decodeReadings(sampleEncoded.data), "Compressed sample cache must still be rejected")

        var future = cache
        future.v = ReadingCache.version + 1
        let futureEncoded = try XCTUnwrap(WatchHandoff.encodedReadings(future))
        XCTAssertNil(WatchHandoff.decodeReadings(futureEncoded.data), "Compressed future schema must still be rejected")
    }

    func testWireBytesStayFarBelowLimitForOneAndTwoMacs() throws {
        for macCount in [1, 2] {
            let cache = makeFixture(macCount: macCount)
            let rawJSON = try RelayEnvelope.encoder.encode(cache)
            let rawPlistBytes = try plistWireBytes(readings: rawJSON)

            let legacyJSON = try legacyEncodedReadings(cache)
            let legacyPlistBytes = try plistWireBytes(readings: legacyJSON)

            let encoded = try XCTUnwrap(WatchHandoff.encodedReadings(cache))
            XCTAssertFalse(encoded.isOverLimit)
            XCTAssertNil(encoded.historyHours)
            XCTAssertLessThan(encoded.data.count, WatchHandoff.payloadLimit / 4, "\(macCount) Mac(s) stays far below 48 KB")

            let optimizedPlistBytes = try plistWireBytes(readings: encoded.data)
            let reductionVsLegacy = (1.0 - Double(optimizedPlistBytes) / Double(legacyPlistBytes)) * 100
            let reductionVsRaw = (1.0 - Double(optimizedPlistBytes) / Double(rawPlistBytes)) * 100

            print(
                String(
                    format: "WATCH_WIRE_METRICS macs=%d raw_plist=%d legacy_plist=%d optimized_plist=%d vs_legacy=%.1f%% vs_raw=%.1f%%",
                    macCount, rawPlistBytes, legacyPlistBytes, optimizedPlistBytes, reductionVsLegacy, reductionVsRaw
                )
            )
            XCTAssertGreaterThan(reductionVsLegacy, 80.0, "\(macCount) Mac(s) should reduce wire bytes by >80% vs legacy")
            XCTAssertGreaterThan(reductionVsRaw, 90.0, "\(macCount) Mac(s) should reduce wire bytes by >90% vs raw")
        }
    }

    func testTrackerSkipsNoOpFlushesAndRetriesFailures() {
        var tracker = WatchHandoffTracker()
        let first = WatchHandoffDigest(readings: Data("payload-a".utf8), connectAvailable: false)
        let firstConnectOn = WatchHandoffDigest(readings: Data("payload-a".utf8), connectAvailable: true)
        let second = WatchHandoffDigest(readings: Data("payload-b".utf8), connectAvailable: false)

        let gen1 = tracker.beginContextSend(first)
        XCTAssertNotNil(gen1)
        XCTAssertNil(tracker.beginContextSend(first), "Concurrent duplicate send is suppressed")
        XCTAssertFalse(tracker.finishContextSend(first, generation: gen1!, succeeded: false))
        XCTAssertNil(tracker.lastDelivered, "Failed send does not mark payload as delivered")

        let gen2 = tracker.beginContextSend(first)
        XCTAssertNotNil(gen2, "Failed payload retries on next flush")
        XCTAssertFalse(tracker.finishContextSend(first, generation: gen2!, succeeded: true))
        XCTAssertEqual(tracker.lastDelivered, first)

        XCTAssertNil(tracker.beginContextSend(first), "No-op flush with identical payload and connectAvailable is skipped")

        let gen3 = tracker.beginContextSend(firstConnectOn)
        XCTAssertNotNil(gen3, "Changing connectAvailable triggers a send")
        XCTAssertFalse(tracker.finishContextSend(firstConnectOn, generation: gen3!, succeeded: true))

        let gen4 = tracker.beginContextSend(second)
        XCTAssertNotNil(gen4, "Changed readings payload triggers a send")
        XCTAssertFalse(tracker.finishContextSend(second, generation: gen4!, succeeded: true))

        tracker.resetDeliveryState()
        XCTAssertNotNil(tracker.beginContextSend(second), "Session reset forces re-delivery to paired Watch")
    }

    func testWireFormatCapabilityNegotiationAndLegacyFallback() throws {
        XCTAssertEqual(WatchHandoff.watchWireFormat(in: [:]), .legacyJSON)
        XCTAssertEqual(WatchHandoff.watchWireFormat(in: [WatchHandoff.wireFormatKey: "unknown"]), .legacyJSON)
        XCTAssertEqual(WatchHandoff.watchWireFormat(in: WatchHandoff.watchCapabilitiesContext), .compactZlib)

        let cache = makeFixture(macCount: 1)
        let legacy = try XCTUnwrap(WatchHandoff.encodedReadings(cache, format: .legacyJSON))
        XCTAssertEqual(legacy.data.first, 0x7B, "Legacy format emits plain JSON for un-updated Watch apps")
        XCTAssertFalse(legacy.data.starts(with: WatchHandoff.compressedMagic))
        XCTAssertFalse(legacy.isOverLimit)
        XCTAssertNotNil(try RelayEnvelope.decoder.decode(ReadingCache.self, from: legacy.data))
        XCTAssertNotNil(WatchHandoff.payload(in: WatchHandoff.context(readings: legacy.data, connectAvailable: true)))
    }

    func testTrackerDefersContextSendDuringInteractiveReplyAndPreservesDurability() {
        var tracker = WatchHandoffTracker()
        let existing = WatchHandoffDigest(readings: Data("existing".utf8), connectAvailable: true)
        let fresh = WatchHandoffDigest(readings: Data("fresh".utf8), connectAvailable: true)

        let initGen = try! XCTUnwrap(tracker.beginContextSend(existing))
        XCTAssertFalse(tracker.finishContextSend(existing, generation: initGen, succeeded: true))

        tracker.beginReplyRefresh()
        XCTAssertTrue(tracker.deferFlushIfReplyInFlight(), "send(_:) during refresh defers updateApplicationContext")
        XCTAssertNil(tracker.beginContextSend(fresh), "No concurrent context send while reply is in flight")

        XCTAssertTrue(tracker.finishReplyRefresh())
        XCTAssertEqual(tracker.lastDelivered, existing, "Reply alone must not advance lastDelivered before updateApplicationContext succeeds")
        XCTAssertNil(
            tracker.beginContextSend(existing),
            "Post-reply deferred flush still skips updateApplicationContext when readings did not change"
        )

        let sendGen = tracker.beginContextSend(fresh)
        XCTAssertNotNil(
            sendGen,
            "Post-reply deferred flush pushes new readings to applicationContext so Watch relaunches stay current if the reply dropped"
        )
        XCTAssertFalse(tracker.finishContextSend(fresh, generation: sendGen!, succeeded: true))
        XCTAssertEqual(tracker.lastDelivered, fresh)
        XCTAssertNil(tracker.beginContextSend(fresh), "Subsequent unchanged flush is skipped")
    }

    func testTrackerDefersNewerSendDuringInFlightContextAndHandlesReset() {
        var tracker = WatchHandoffTracker()
        let first = WatchHandoffDigest(readings: Data("v1".utf8), connectAvailable: false)
        let second = WatchHandoffDigest(readings: Data("v2".utf8), connectAvailable: false)

        let gen1 = tracker.beginContextSend(first)
        XCTAssertNotNil(gen1)
        XCTAssertNil(tracker.beginContextSend(second), "Newer payload defers while prior context send is in flight")
        XCTAssertTrue(
            tracker.finishContextSend(first, generation: gen1!, succeeded: true),
            "Completing prior send signals immediate follow-up flush for newer payload"
        )
        let gen2 = tracker.beginContextSend(second)
        XCTAssertNotNil(gen2)

        tracker.resetDeliveryState()
        XCTAssertTrue(
            tracker.finishContextSend(second, generation: gen2!, succeeded: true),
            "Session reset mid-flight invalidates stale completion and triggers re-flush"
        )
        XCTAssertNil(tracker.lastDelivered, "Stale generation must not mark new session as delivered")
        XCTAssertNotNil(tracker.beginContextSend(second))
    }

    func testWatchWakeupDecodesAndWritesIdenticalApplicationContextOnce() throws {
        let base = makeFixture(macCount: 1)
        let first = base.mergingUpdate(base, now: now)
        let firstEncoded = try XCTUnwrap(WatchHandoff.encodedReadings(first))
        let firstContext = WatchHandoff.context(readings: firstEncoded.data, connectAvailable: true)

        var decoder = WatchContextDecoder()
        var decodes = 0
        var writes = 0
        var connectUpdates = 0
        var persisted: ReadingCache?
        var memory: ReadingCache?

        func receive(_ context: [String: Any], needsValidation: Bool = false) {
            let update = decoder.decodeIfChanged(context) { data in
                decodes += 1
                return WatchHandoff.decodeReadings(data)
            }
            guard let update else { return }
            connectUpdates += 1
            guard let incoming = update.cache else { return }
            let merged = memory?.mergingUpdate(incoming, now: now) ?? incoming
            memory = merged
            if WatchCacheWritePolicy.shouldWrite(merged: merged, persisted: persisted, needsValidation: needsValidation) {
                writes += 1
                persisted = merged
            }
        }

        receive(firstContext)
        receive(firstContext)
        receive(firstContext)
        XCTAssertEqual(decodes, 1, "Three deliveries of the same applicationContext on a cold wakeup must decode once")
        XCTAssertEqual(writes, 1, "Identical cache on wakeup must write to disk once")
        XCTAssertEqual(connectUpdates, 1)

        if let current = memory {
            XCTAssertFalse(WatchCacheWritePolicy.shouldWrite(merged: current, persisted: persisted, needsValidation: false))
            XCTAssertTrue(WatchCacheWritePolicy.shouldWrite(merged: current, persisted: persisted, needsValidation: true),
                          "A pending account validation gate still requires a validated write")
            XCTAssertTrue(WatchCacheWritePolicy.shouldWrite(merged: current, persisted: nil, needsValidation: false),
                          "A previously failed save still retries writing")
        }

        let toggledContext = WatchHandoff.context(readings: firstEncoded.data, connectAvailable: false)
        receive(toggledContext)
        XCTAssertEqual(connectUpdates, 2, "Changing connectAvailable must still deliver")
        XCTAssertEqual(decodes, 1, "Unchanged readings bytes must not re-decompress when only connectAvailable changed")
        XCTAssertEqual(writes, 1, "Unchanged readings bytes must not trigger a disk rewrite when only connectAvailable changed")

        let broken = WatchHandoff.context(readings: Data("corrupt".utf8), connectAvailable: false)
        receive(broken)
        XCTAssertEqual(decodes, 2)

        var second = first
        second.savedAt = now.addingTimeInterval(60)
        second.items[0].provider.windows[0].used = 88
        if var source = second.relaySnapshot?.sources[0] {
            source.envelope.checkedAt = now.addingTimeInterval(60)
            source.envelope.providers[0].windows[0].used = 88
            second.relaySnapshot?.sources[0] = source
        }
        let reconciledSecond = second.mergingUpdate(second, now: now.addingTimeInterval(60))
        let secondEncoded = try XCTUnwrap(WatchHandoff.encodedReadings(reconciledSecond))
        let secondContext = WatchHandoff.context(readings: secondEncoded.data, connectAvailable: false)
        receive(secondContext)
        receive(secondContext)
        XCTAssertEqual(decodes, 3)
        XCTAssertEqual(writes, 2)

        decoder.reset()
        receive(secondContext)
        XCTAssertEqual(decodes, 4, "Resetting decoder allows re-delivery after account changes")
        XCTAssertEqual(writes, 2, "Re-decoding an already persisted cache still skips redundant disk write")
    }
}
