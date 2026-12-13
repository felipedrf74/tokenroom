import XCTest
@testable import Tokenroom

final class PhoneCredentialTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)

    private func storage() throws -> (URL, UserDefaults) {
        let suite = "tokenroom.tests.credentials.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("local", forKey: "relaySourceID")
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        return (folder.appendingPathComponent(ReadingCache.fileName), defaults)
    }

    private func cache(_ credentials: PhoneCredentials = .init(), used: Double = 80) -> ReadingCache {
        let providers = [Provider.deepseek, .openai].map { provider in
            RelayProvider(id: provider.id, name: provider.id, shortName: provider.id, monogram: "P", tint: "#000000",
                          state: "live", checkedAt: now, primaryWindowID: "weekly",
                          windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: used)])
        }
        let local = RelayMerge.Source(id: "local", label: "This iPhone",
                                      envelope: .init(producer: "iphone", appVersion: "", checkedAt: now, providers: providers),
                                      kind: .thisPhone)
        return ReadingCache(savedAt: now, isSample: false,
                            items: ReadingAssembler.assemble(sources: [local], histories: [:], now: now).connected,
                            localSource: .init(local), credentialRevisions: credentials.revisions.isEmpty ? nil : credentials.revisions)
    }

    func testPendingHidesOnlyAffectedLegacyRowsAndFailedMutationRestoresThem() throws {
        let (url, defaults) = try storage()
        var old = cache()
        old.items = old.items.map { .init(provider: $0.provider, source: $0.source) }
        try old.save(to: url)
        let initial = try PhoneCredentials.load(at: url)
        XCTAssertEqual(initial, PhoneCredentials())
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults), old)
        let pending = try initial.begin([.deepseek], at: url)
        XCTAssertEqual(pending.pending, ["deepseek"])
        XCTAssertNotNil(pending.revisions["deepseek"])
        let visible = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
        XCTAssertEqual(visible.items.map(\.id), ["openai"])
        XCTAssertEqual(visible.localSource?.envelope.providers.map(\.id), ["openai"])
        XCTAssertFalse(PhoneCacheAccess.accepts(visible, defaults: defaults, at: url))
        XCTAssertNil(try PhoneCacheAccess.commit(cache(pending), at: url, defaults: defaults, generation: nil))
        XCTAssertNil(try PhoneCacheAccess.withCurrentCredentials(pending, at: url) { XCTFail() })
        XCTAssertEqual(try pending.finish([.deepseek], at: url, restoring: initial), initial)
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults), old)
    }

    func testInterruptedChangeRecoversBothPlansWithoutChangingSiblingOrTrustingLateFinish() throws {
        let (url, _) = try storage()
        let previous = try PhoneCredentials().begin([.openai], at: url).finish([.openai], at: url)
        let plans: Set<Provider> = [.cursor, .grokBot]
        let pending = try previous.begin(plans, at: url)
        try CacheFileLock.withLock(beside: url) {
            XCTAssertThrowsError(try pending.finish(plans, at: url)) { XCTAssertTrue($0 is CacheFileLock.Busy) }
            XCTAssertThrowsError(try PhoneCredentials.recover(at: url))
        }
        XCTAssertEqual(try PhoneCredentials.load(at: url), pending)
        let recovered = try PhoneCredentials.recover(at: url)
        XCTAssertTrue(recovered.pending.isEmpty)
        for plan in plans {
            XCTAssertNotNil(recovered.revisions[plan.id])
            XCTAssertNotEqual(recovered.revisions[plan.id], pending.revisions[plan.id])
            XCTAssertFalse(recovered.permitsEcho(plan.id))
        }
        XCTAssertEqual(recovered.revisions["openai"], previous.revisions["openai"])
        XCTAssertThrowsError(try pending.finish(plans, at: url, restoring: previous))
        XCTAssertEqual(try PhoneCredentials.recover(at: url), recovered)
    }

    func testChangedKeyRejectsOldWidgetCommitAndHistoryEvenAfterRelaunchAndRemoval() throws {
        let (url, defaults) = try storage()
        let first = try PhoneCredentials().begin([.deepseek], at: url).finish([.deepseek], at: url)
        var old = cache(first)
        old.localSource?.envelope.providers[0].checkedAt = now.addingTimeInterval(10)
        try old.save(to: url)
        let pending = try first.begin([.deepseek], at: url)
        let second = try pending.finish([.deepseek], at: url)
        XCTAssertNotEqual(second.revisions, pending.revisions)
        XCTAssertNotEqual(second.revisions, first.revisions)
        XCTAssertEqual(try PhoneCredentials.recover(at: url), second)
        XCTAssertFalse(PhoneCacheAccess.accepts(old, defaults: defaults, at: url))
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.items.map(\.id), ["openai"])
        let saved = try XCTUnwrap(PhoneCacheAccess.commit(cache(second, used: 12), at: url, defaults: defaults,
                                                        generation: nil, now: now.addingTimeInterval(20)))
        XCTAssertEqual(saved.items.first { $0.id == "deepseek" }?.provider.primaryWindow?.used, 12)
        XCTAssertTrue(PhoneCacheAccess.accepts(saved, defaults: defaults, at: url))
        XCTAssertNil(try PhoneCacheAccess.commit(old, at: url, defaults: defaults, generation: nil))
        XCTAssertNil(try PhoneCacheAccess.withCurrentCredentials(first, at: url) { XCTFail() })
        XCTAssertEqual(try PhoneCacheAccess.withCurrentCredentials(second, at: url) {
            XCTAssertThrowsError(try second.begin([.deepseek], at: url))
            return true
        }, true)
        XCTAssertEqual(ReadingCache.load(from: url), saved)
        let removed = try second.begin([.deepseek], at: url).finish([.deepseek], at: url)
        XCTAssertFalse(removed.permitsEcho("deepseek"))
        XCTAssertNil(try PhoneCacheAccess.commit(saved, at: url, defaults: defaults, generation: nil))
        XCTAssertNil(try PhoneCacheAccess.withCurrentCredentials(second, at: url) { XCTFail() })
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.items.map(\.id), ["openai"])
    }

    func testOwnEchoAlwaysExcludedEvenWithMatchingCacheStampWhilePeerAndDirectReadSurvive() throws {
        let (url, defaults) = try storage()
        let current = try PhoneCredentials().begin([.deepseek], at: url).finish([.deepseek], at: url)
        for offset in [-60.0, 60.0] {
            var input = cache(current)
            var echo = try XCTUnwrap(input.localSource)
            echo.kind = .otherPhone
            echo.label = "iPhone"
            echo.envelope.checkedAt = now.addingTimeInterval(offset)
            var peer = echo
            peer.id = "peer"
            input.relaySnapshot = .init(checkedAt: now, sources: [echo, peer])
            let direct = current.filtered(input, sourceID: nil)
            XCTAssertEqual(direct.localSource, input.localSource)
            XCTAssertEqual(direct.items, input.items)
            XCTAssertEqual(direct.relaySnapshot?.sources.first?.envelope.providers.map(\.id), ["openai"])
            XCTAssertEqual(direct.relaySnapshot?.sources.last, peer)
            input.localSource = nil
            input.items = ReadingAssembler.assemble(sources: [echo.source], histories: [:], now: now).connected
            try input.save(to: url)
            let loaded = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
            XCTAssertEqual(loaded.items.map(\.id), ["openai"])
            XCTAssertEqual(loaded.relaySnapshot, direct.relaySnapshot)
            input.items = ReadingAssembler.assemble(sources: [peer.source], histories: [:], now: now).connected
            XCTAssertEqual(current.filtered(input, sourceID: "local").items, input.items)
        }
    }

    func testCommitDoesNotLetLaterOwnPublicationReplaceNewDirectReading() throws {
        let (url, defaults) = try storage()
        let current = try PhoneCredentials().begin([.deepseek], at: url).finish([.deepseek], at: url)
        var old = cache()
        var published = try XCTUnwrap(old.localSource)
        published.kind = .otherPhone
        published.envelope.checkedAt = now.addingTimeInterval(60)
        old.relaySnapshot = .init(checkedAt: now, sources: [published])
        try old.save(to: url)
        var replacement = cache(current, used: 12)
        replacement.relaySnapshot = old.relaySnapshot
        let result = try XCTUnwrap(PhoneCacheAccess.commit(replacement, at: url, defaults: defaults,
                                                         generation: nil, now: now.addingTimeInterval(120)))
        XCTAssertEqual(result.items.first { $0.id == "deepseek" }?.provider.primaryWindow?.used, 12)
        XCTAssertEqual(result.localSource?.envelope.providers.first { $0.id == "deepseek" }?.primaryWindow?.used, 12)
        XCTAssertEqual(result.relaySnapshot?.sources.first?.envelope.providers.map(\.id), ["openai"])
        XCTAssertEqual(ReadingCache.load(from: url), result)
    }

    func testUnreadableOrMalformedMetadataNeverGrantsLegacyAccessOrOverwritesState() throws {
        let (url, defaults) = try storage()
        let legacy = cache()
        try legacy.save(to: url)
        let sidecar = url.appendingPathExtension("credentials")
        try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: false)
        XCTAssertThrowsError(try PhoneCredentials.load(at: url))
        XCTAssertNil(PhoneCacheAccess.load(at: url, defaults: defaults))
        try FileManager.default.removeItem(at: sidecar)
        for bytes in [Data(), Data(#"{"revisions":{},"pending":["openai"]}"#.utf8)] {
            try bytes.write(to: sidecar)
            XCTAssertThrowsError(try PhoneCredentials.recover(at: url))
            XCTAssertThrowsError(try PhoneCredentials().begin([.openai], at: url))
            XCTAssertFalse(PhoneCacheAccess.accepts(legacy, defaults: defaults, at: url))
            XCTAssertNil(PhoneCacheAccess.load(at: url, defaults: defaults))
            XCTAssertThrowsError(try PhoneCacheAccess.commit(legacy, at: url, defaults: defaults, generation: nil))
            XCTAssertThrowsError(try PhoneCacheAccess.withCurrentCredentials(.init(), at: url) { XCTFail() })
            XCTAssertEqual(try Data(contentsOf: sidecar), bytes)
            XCTAssertEqual(ReadingCache.load(from: url), legacy)
        }
    }

    func testInMemoryChangeAndRollbackPreservePriorRevision() throws {
        let initial = try PhoneCredentials.load(at: nil)
        let first = try initial.begin([.openai], at: nil).finish([.openai], at: nil)
        let pending = try first.begin([.openai], at: nil)
        XCTAssertEqual(try pending.finish([.openai], at: nil, restoring: first), first)
        XCTAssertEqual(try PhoneCacheAccess.withCurrentCredentials(first, at: nil) { true }, true)
    }
}
