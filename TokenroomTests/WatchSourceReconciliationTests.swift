import XCTest
@testable import Tokenroom

final class WatchSourceReconciliationTests: XCTestCase, @unchecked Sendable {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)

    private func source(_ id: String, providers: [String], at date: Date, kind: CollectorKind = .mac) -> RelayMerge.Source {
        let readings = providers.map { id in
            let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 40,
                                     resetsAt: now.addingTimeInterval(86_400), periodSec: 7 * 86_400)
            return RelayProvider(id: id, name: id, shortName: id, monogram: "X", tint: "#000000",
                                 state: "live", checkedAt: date, primaryWindowID: window.id, windows: [window])
        }
        return .init(id: id, label: kind == .thisPhone ? "This iPhone" : "Mac", envelope:
                        .init(producer: kind == .mac ? "mac" : "iphone", appVersion: "1", checkedAt: date, providers: readings), kind: kind)
    }

    private func phone(_ source: RelayMerge.Source, savedAt date: Date, other: [RelayMerge.Source] = [], generation: String = "generation-current") -> ReadingCache {
        var local = ReadingCache.SourceSnapshot(source)
        local.accountGeneration = generation
        return .init(savedAt: date, isSample: false,
                     items: ReadingAssembler.assemble(sources: [source] + other, histories: [:], now: date).connected,
                     accountGeneration: generation, localSource: local)
    }

    private func cloud(_ sources: [RelayMerge.Source], at date: Date) -> ReadingCache {
        .init(savedAt: date, isSample: false,
              items: ReadingAssembler.assemble(sources: sources, histories: [:], now: date).connected,
              relaySnapshot: .init(checkedAt: date, sources: sources.map(ReadingCache.SourceSnapshot.init)))
    }

    func testEqualClockCheckpointsAdoptIncomingMembershipAndMeasurementsWithOrWithoutRelay() {
        let first = source("paired", providers: ["one", "removed"], at: now, kind: .thisPhone)
        var next = source("paired", providers: ["one", "added"], at: now, kind: .thisPhone)
        next.envelope.providers[0].windows[0].used = 77
        let mac = source("mac", providers: ["other"], at: now)
        for withRelay in [false, true] {
            var old = phone(first, savedAt: now, other: [mac])
            var incoming = phone(next, savedAt: now, other: [mac])
            if withRelay {
                old.relaySnapshot = cloud([mac], at: now).relaySnapshot
                incoming.relaySnapshot = old.relaySnapshot
            }
            let result = old.mergingUpdate(incoming, now: now)
            XCTAssertEqual(result.relaySnapshot, incoming.relaySnapshot)
            XCTAssertEqual(result.localSource, incoming.localSource)
            XCTAssertEqual(Set(result.items.map(\.id)), ["one", "added", "other"])
            XCTAssertEqual(result.items.first { $0.id == "one" }?.provider.primaryWindow?.used, 77)
            XCTAssertEqual(result.items.first { $0.id == "other" }?.sourceID, mac.id)
            XCTAssertNil(result.cloudReadAt)
        }
    }

    func testWithoutRelayNewerProviderSurvivesButRemovedAndSignedOutReadingsDoNotReturn() {
        let before = now.addingTimeInterval(-60)
        let widget = phone(source("paired", providers: ["one", "two", "removed"], at: before, kind: .thisPhone),
                           savedAt: before, other: [source("mac", providers: ["gone"], at: before)])
        var app = source("paired", providers: ["one", "two"], at: now, kind: .thisPhone)
        app.envelope.providers[0].checkedAt = now.addingTimeInterval(-600)
        app.envelope.providers[1].state = "signedOut"
        app.envelope.providers[1].windows = []
        app.envelope.providers[1].checkedAt = nil
        let checkpoint = phone(app, savedAt: now)
        for result in [widget.mergingUpdate(checkpoint, now: now), checkpoint.mergingUpdate(widget, now: now)] {
            XCTAssertNil(result.relaySnapshot)
            XCTAssertEqual(result.localSource?.envelope.providers.map(\.id), ["one", "two"])
            XCTAssertEqual(result.localSource?.envelope.providers.last?.state, "signedOut")
            XCTAssertEqual(result.items.map(\.id), ["one"])
            XCTAssertEqual(result.items.first?.provider.checkedAt, before)
            XCTAssertEqual(result.localSource?.envelope.providers.first, result.items.first?.provider)
        }
    }

    func testWatchHandoffCannotCarryThePriorAccountsReadingOverAnOfflineReplacement() throws {
        let before = now.addingTimeInterval(-60)
        let previous = phone(source("paired", providers: ["one"], at: before, kind: .thisPhone), savedAt: before)
        var changed = source("paired", providers: ["one"], at: now, kind: .thisPhone)
        changed.envelope.providers[0].checkedAt = nil
        changed.envelope.providers[0].fetchedAt = nil
        changed.envelope.providers[0].windows = []
        changed.envelope.providers[0].state = "unreachable"
        var next = phone(changed, savedAt: now)
        next.credentialRevisions = ["one": UUID()]
        for format in [WatchHandoff.WireFormat.legacyJSON, .compactZlib] {
            let data = try XCTUnwrap(WatchHandoff.encodedReadings(next, format: format))
            let fresh = try XCTUnwrap(WatchHandoff.decodeReadings(data.data))
            XCTAssertNil(fresh.credentialRevisions)
            let result = previous.mergingUpdate(fresh, now: now)
            XCTAssertEqual(result.localSource?.envelope.providers.first?.state, "unreachable")
            XCTAssertFalse(result.items.contains { $0.provider.isLive })
        }
    }

    func testReleasedWatchReaderSelectsTheReplacementBeforeMergingDatedReadings() throws {
        let start = now.addingTimeInterval(-60)
        let old = phone(source("paired", providers: ["one"], at: start, kind: .thisPhone), savedAt: start)
        var changed = source("paired", providers: ["one"], at: now, kind: .thisPhone)
        changed.envelope.providers[0].checkedAt = nil
        changed.envelope.providers[0].windows = []
        changed.envelope.providers[0].state = "unreachable"
        var next = phone(changed, savedAt: now)
        next.relaySnapshot = cloud([], at: now).relaySnapshot
        next.credentialRevisions = ["one": UUID()]
        for format in [WatchHandoff.WireFormat.legacyJSON, .compactZlib] {
            func generation(_ cache: ReadingCache) throws -> String {
                let wire = try XCTUnwrap(WatchHandoff.encodedReadings(cache, format: format))
                let decoded = try XCTUnwrap(WatchHandoff.decodeReadings(wire.data))
                XCTAssertEqual(decoded.localSource?.accountGeneration, cache.localSource?.accountGeneration)
                let json = WatchHandoff.decompressedWireJSON(wire.data) ?? wire.data
                let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
                let local = raw["localSource"] as? [String: Any]
                return try XCTUnwrap(local?["accountGeneration"] as? String ?? raw["localSourceAccountGeneration"] as? String)
            }
            let candidate = try generation(next)
            XCTAssertNotEqual(candidate, try generation(old))
            XCTAssertEqual(candidate, try generation(next))
            var rotated = next
            rotated.credentialRevisions = ["one": UUID()]
            XCTAssertNotEqual(candidate, try generation(rotated))
            let releasedSelectsIncoming = candidate != old.localSource?.accountGeneration && next.savedAt >= old.savedAt
            XCTAssertTrue(releasedSelectsIncoming)
        }
    }

    func testWatchUpgradeRecoversThePhoneGenerationFromTheReleasedCache() throws {
        let start = now.addingTimeInterval(-120)
        let change = now.addingTimeInterval(-60)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var first = phone(source("paired", providers: ["one"], at: start, kind: .thisPhone), savedAt: start)
        first.credentialRevisions = ["one": UUID()]
        let legacy = try XCTUnwrap(WatchHandoff.encodedReadings(first, format: .legacyJSON))
        try legacy.data.write(to: url)
        let upgraded = try XCTUnwrap(ReadingCache.load(from: url))
        XCTAssertEqual(upgraded.localSource?.accountGeneration, first.accountGeneration)
        XCTAssertNotNil(upgraded.localSource?.providerGenerations?["one"])
        let mac = source("mac", providers: ["other"], at: now)
        let watched = upgraded.mergingUpdate(cloud([mac], at: now), now: now)
        var replacement = source("paired", providers: ["one"], at: change, kind: .thisPhone)
        replacement.envelope.providers[0].checkedAt = nil
        replacement.envelope.providers[0].windows = []
        replacement.envelope.providers[0].state = "unreachable"
        var next = phone(replacement, savedAt: change)
        next.credentialRevisions = ["one": UUID()]
        for format in [WatchHandoff.WireFormat.legacyJSON, .compactZlib] {
            let wire = try XCTUnwrap(WatchHandoff.encodedReadings(next, format: format))
            let delayed = try XCTUnwrap(WatchHandoff.decodeReadings(wire.data))
            let merged = watched.mergingUpdate(delayed, now: now)
            XCTAssertEqual(merged.items.map(\.id), ["other"])
            XCTAssertEqual(merged.localSource?.envelope, replacement.envelope)
        }
    }

    func testLaterWatchCloudReadDoesNotOutrankAnEarlierPhoneAccountChange() throws {
        let start = now.addingTimeInterval(-120)
        let change = now.addingTimeInterval(-60)
        let first = phone(source("paired", providers: ["one"], at: start, kind: .thisPhone), savedAt: start)
        let mac = source("mac", providers: ["other"], at: now)
        let watched = first.mergingUpdate(cloud([mac], at: now), now: now)
        for removed in [false, true] {
            var next = phone(source("paired", providers: removed ? [] : ["one"], at: change, kind: .thisPhone), savedAt: change)
            if !removed {
                next.localSource?.envelope.providers[0].checkedAt = nil
                next.localSource?.envelope.providers[0].windows = []
                next.localSource?.envelope.providers[0].state = "unreachable"
                next.items = []
            }
            next.credentialRevisions = ["one": UUID()]
            for format in [WatchHandoff.WireFormat.legacyJSON, .compactZlib] {
                let wire = try XCTUnwrap(WatchHandoff.encodedReadings(next, format: format))
                let delayed = try XCTUnwrap(WatchHandoff.decodeReadings(wire.data))
                for merged in [watched.mergingUpdate(delayed, now: now), delayed.mergingUpdate(watched, now: now)] {
                    XCTAssertEqual(merged.items.map(\.id), ["other"])
                    XCTAssertEqual(merged.relaySnapshot, watched.relaySnapshot)
                    XCTAssertEqual(merged.localSource?.envelope, next.localSource?.envelope)
                }
            }
        }
    }

    func testReplacedCredentialsExcludeNewerOldReadingAndHistoryOnlyForThatProvider() throws {
        let first = source("paired", providers: ["one", "two"], at: now, kind: .thisPhone)
        var next = first
        for index in next.envelope.providers.indices {
            next.envelope.providers[index].checkedAt = now.addingTimeInterval(-30)
            next.envelope.providers[index].windows[0].used = 12
        }
        var old = phone(first, savedAt: now)
        var week = UsageHistory(endingAt: now)
        week.record(40, at: now)
        for index in old.items.indices { old.items[index].history = ["weekly": week] }
        old.credentialRevisions = ["one": UUID(), "two": UUID()]
        var incoming = phone(next, savedAt: now)
        incoming.credentialRevisions = old.credentialRevisions
        incoming.credentialRevisions?["one"] = UUID()
        for withRelay in [false, true] {
            if withRelay { incoming.relaySnapshot = cloud([], at: now).relaySnapshot }
            let result = old.mergingUpdate(incoming, now: now)
            let decoded = try RelayEnvelope.decoder.decode(ReadingCache.self, from: RelayEnvelope.encoder.encode(result))
            XCTAssertEqual(decoded.credentialRevisions, incoming.credentialRevisions)
            let one = try XCTUnwrap(decoded.items.first { $0.id == "one" })
            let two = try XCTUnwrap(decoded.items.first { $0.id == "two" })
            XCTAssertEqual(one.provider.primaryWindow?.used, 12)
            XCTAssertTrue(one.history.isEmpty)
            XCTAssertEqual(two.provider.primaryWindow?.used, 40)
            XCTAssertEqual(two.history["weekly"], week)
            XCTAssertEqual(decoded.localSource?.envelope.providers, [one.provider, two.provider])
        }
    }

    func testNewerFilteredEchoCannotRemoveStampedDirectReading() {
        let before = now.addingTimeInterval(-60)
        var direct = phone(source("paired", providers: ["direct", "removed"], at: before, kind: .thisPhone), savedAt: before)
        direct.credentialRevisions = ["direct": UUID()]
        let published = cloud([source("paired", providers: [], at: now, kind: .otherPhone)], at: now)
        for result in [published.mergingUpdate(direct, now: now), direct.mergingUpdate(published, now: now)] {
            XCTAssertEqual(result.items.map(\.id), ["direct"])
            XCTAssertEqual(result.items.first?.provider.checkedAt, before)
            XCTAssertEqual(result.credentialRevisions, direct.credentialRevisions)
        }
    }

    func testCloudReadFollowsRealSuccessWithinGenerationOnly() {
        let before = now.addingTimeInterval(-60)
        var prior = phone(source("paired", providers: [], at: before, kind: .thisPhone), savedAt: before)
        prior.cloudReadAt = before
        var checkpoint = phone(source("paired", providers: ["local"], at: now, kind: .thisPhone), savedAt: now)
        let invalidOrOlder: [Date?] = [nil, now.addingTimeInterval(-600), now.addingTimeInterval(1)]
        for date in invalidOrOlder {
            checkpoint.cloudReadAt = date
            for result in [prior.mergingUpdate(checkpoint, now: now), checkpoint.mergingUpdate(prior, now: now)] {
                XCTAssertEqual(result.cloudReadAt, before)
                XCTAssertEqual(result.savedAt, now)
                XCTAssertTrue(result.needsWidgetRefresh(at: now, maxAge: 60))
            }
        }
        XCTAssertNil(checkpoint.mergingUpdate(checkpoint, now: now).cloudReadAt)
        prior.relaySnapshot = cloud([], at: before).relaySnapshot
        checkpoint.cloudReadAt = nil
        XCTAssertEqual(prior.mergingUpdate(checkpoint, now: now).cloudReadAt, before)
        checkpoint.accountGeneration = "new-generation"
        checkpoint.localSource?.accountGeneration = checkpoint.accountGeneration
        XCTAssertNil(prior.mergingUpdate(checkpoint, now: now).cloudReadAt)
    }

    func testUnpublishedPhoneSourceSurvivesNewerWholeCloudReadInEitherOrder() {
        let local = source("paired", providers: ["phone-only"], at: now, kind: .thisPhone)
        let handover = phone(local, savedAt: now)
        let relay = cloud([], at: now.addingTimeInterval(60))
        for result in [handover.mergingUpdate(relay), relay.mergingUpdate(handover)] {
            XCTAssertEqual(result.items.map(\.id), ["phone-only"])
            XCTAssertEqual(result.items.first?.provider.checkedAt, now)
            XCTAssertEqual(result.localSource?.accountGeneration, "generation-current")
        }
    }

    func testNewerPhoneRemovalIsNotUndoneByOlderCloudSourceInLaterRead() {
        let old = source("paired", providers: ["removed"], at: now, kind: .thisPhone)
        let removal = source("paired", providers: [], at: now.addingTimeInterval(30), kind: .thisPhone)
        let removed = phone(removal, savedAt: now.addingTimeInterval(30))
        let laterRead = cloud([old], at: now.addingTimeInterval(60))
        XCTAssertTrue(removed.mergingUpdate(laterRead).items.isEmpty)
        XCTAssertTrue(laterRead.mergingUpdate(removed).items.isEmpty)
    }

    func testNewerPublishedRemovalRejectsDelayedPhoneSourceDespiteNewCacheDate() {
        let old = source("paired", providers: ["removed"], at: now, kind: .thisPhone)
        let removal = source("paired", providers: [], at: now.addingTimeInterval(30), kind: .otherPhone)
        let publishedRemoval = cloud([removal], at: now.addingTimeInterval(60))
        let delayed = phone(old, savedAt: now.addingTimeInterval(90))
        XCTAssertTrue(publishedRemoval.mergingUpdate(delayed).items.isEmpty)
    }

    func testUnrelatedSourceDeletionKeepsCloudAuthorityWhilePhoneSourceSurvives() {
        let local = source("paired", providers: ["local"], at: now, kind: .thisPhone)
        let deleted = source("deleted-mac", providers: ["deleted"], at: now)
        let handover = phone(local, savedAt: now, other: [deleted])
        let retained = source("retained-mac", providers: ["retained"], at: now.addingTimeInterval(30))
        let result = handover.mergingUpdate(cloud([retained], at: now.addingTimeInterval(60)))
        XCTAssertEqual(Set(result.items.map(\.id)), ["local", "retained"])
        XCTAssertFalse(result.items.contains { $0.id == "deleted" })
    }

    func testLegacyCacheDecodeAndMembershipBehaviorRemain() throws {
        let old = ReadingCache(savedAt: now, isSample: false,
                               items: ReadingAssembler.assemble(sources: [source("mac", providers: ["old"], at: now)], histories: [:], now: now).connected)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: RelayEnvelope.encoder.encode(old)) as? [String: Any])
        var items = try XCTUnwrap(json["items"] as? [[String: Any]])
        for index in items.indices {
            items[index].removeValue(forKey: "sourceID")
        }
        json["items"] = items
        json.removeValue(forKey: "accountGeneration")
        json.removeValue(forKey: "localSource")
        json.removeValue(forKey: "relaySnapshot")
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try RelayEnvelope.decoder.decode(ReadingCache.self, from: data)
        XCTAssertNil(decoded.localSource)
        XCTAssertNil(decoded.relaySnapshot)
        XCTAssertNil(decoded.accountGeneration)
        XCTAssertNil(decoded.credentialRevisions)
        XCTAssertNil(decoded.items.first?.sourceID)
        XCTAssertTrue(decoded.mergingUpdate(ReadingCache(savedAt: now.addingTimeInterval(10), isSample: false, items: [])).items.isEmpty)
        XCTAssertTrue(ReadingCache(savedAt: now.addingTimeInterval(10), isSample: false, items: []).mergingUpdate(decoded).items.isEmpty)
    }

    func testOptionalSnapshotFieldsDecodeWithoutKindOrGeneration() throws {
        let handover = phone(source("paired", providers: ["local"], at: now, kind: .thisPhone), savedAt: now)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: RelayEnvelope.encoder.encode(handover)) as? [String: Any])
        var local = try XCTUnwrap(json["localSource"] as? [String: Any])
        local.removeValue(forKey: "kind")
        local.removeValue(forKey: "accountGeneration")
        json["localSource"] = local
        let decoded = try RelayEnvelope.decoder.decode(ReadingCache.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.localSource?.kind)
        XCTAssertNil(decoded.localSource?.accountGeneration)
        let merged = decoded.mergingUpdate(cloud([], at: now.addingTimeInterval(60)))
        XCTAssertEqual(merged.items.map(\.id), ["local"])
        XCTAssertEqual(merged.localSource?.accountGeneration, "generation-current")
        let updated = phone(source("paired", providers: ["updated"], at: now.addingTimeInterval(30), kind: .thisPhone),
                            savedAt: now.addingTimeInterval(30))
        XCTAssertEqual(merged.mergingUpdate(updated).items.map(\.id), ["updated"])
    }

    func testNewPhoneCheckReplacesOnlyItsOlderPublishedSource() {
        let old = source("paired", providers: ["local"], at: now, kind: .otherPhone)
        var fresh = source("paired", providers: ["local"], at: now.addingTimeInterval(30), kind: .thisPhone)
        fresh.envelope.providers[0].windows[0].used = 70
        let unrelated = source("mac", providers: ["unrelated"], at: now.addingTimeInterval(20))
        let result = cloud([old, unrelated], at: now.addingTimeInterval(60))
            .mergingUpdate(phone(fresh, savedAt: now.addingTimeInterval(30)))
        XCTAssertEqual(Set(result.items.map(\.id)), ["local", "unrelated"])
        XCTAssertEqual(result.items.first { $0.id == "local" }?.provider.primaryWindow?.used, 70)
        XCTAssertEqual(result.items.first { $0.id == "local" }?.provider.checkedAt, now.addingTimeInterval(30))
        XCTAssertEqual(result.items.first { $0.id == "local" }?.sourceID, "paired")
    }

    func testCompleteCloudSnapshotsWithoutPhoneMetadataKeepDeletionPolicy() {
        let first = cloud([source("mac", providers: ["removed"], at: now)], at: now)
        let removed = cloud([], at: now.addingTimeInterval(60))
        XCTAssertTrue(first.mergingUpdate(removed).items.isEmpty)
        XCTAssertTrue(removed.mergingUpdate(first).items.isEmpty)
    }

    func testDifferentPhoneGenerationDoesNotInheritPreviousCloudMembership() {
        let old = phone(source("paired", providers: ["old-local"], at: now, kind: .thisPhone), savedAt: now, generation: "old-generation")
            .mergingUpdate(cloud([source("old-mac", providers: ["old-cloud"], at: now)], at: now.addingTimeInterval(10)))
        let current = phone(source("paired", providers: ["new-local"], at: now.addingTimeInterval(20), kind: .thisPhone),
                            savedAt: now.addingTimeInterval(20), generation: "new-generation")
        let changed = old.mergingUpdate(current)
        XCTAssertEqual(changed.items.map(\.id), ["new-local"])
        XCTAssertNil(changed.relaySnapshot)
        XCTAssertEqual(changed.localSource?.accountGeneration, "new-generation")
        XCTAssertEqual(changed.mergingUpdate(old), changed, "A delayed previous-generation cache cannot reopen its membership")
    }

    func testWinningCollectorHistoryIsKeptWithReconciledReading() {
        let local = source("paired", providers: ["local"], at: now, kind: .thisPhone)
        var handover = phone(local, savedAt: now)
        var week = UsageHistory(endingAt: now)
        week.record(40, at: now)
        handover.items[0].history = ["weekly": week]
        let result = handover.mergingUpdate(cloud([], at: now.addingTimeInterval(60)))
        XCTAssertEqual(result.items.first?.history["weekly"], week)
    }
}
