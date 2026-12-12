import XCTest
@testable import Tokenroom

final class RelayObservationTests: XCTestCase {
    private let checked = Date(timeIntervalSince1970: 1_700_000_000)

    private func envelope(observedAt: Date? = nil) throws -> RelayEnvelope {
        let windows = [
            QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 36, resetsAt: nil),
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 12,
                        resetsAt: checked.addingTimeInterval(3_600), windowSeconds: 18_000,
                        observedAt: observedAt, observationSource: observedAt == nil ? nil : "codexSession")
        ]
        let snapshot = try QuotaSnapshot.headlined(by: windows, provider: .openai, fetchedAt: checked.addingTimeInterval(-120))
        let row = RelayProvider(provider: .openai, status: .live(snapshot), checkedAt: checked)
        return RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: checked.addingTimeInterval(300), providers: [row])
    }

    func testPartialObservationKeepsItsCaptureTimeThroughRelayAndLocalCodecs() throws {
        let captured = checked.addingTimeInterval(90.25)
        let original = try envelope(observedAt: captured)
        let wire = try original.encoded()
        let decoded = try XCTUnwrap(RelayEnvelope.read(wire).envelope)
        XCTAssertEqual(decoded.minReader, 1)
        XCTAssertEqual(decoded, original)
        let row = try XCTUnwrap(decoded.providers.first)
        XCTAssertEqual(row.checkedAt, checked)
        XCTAssertEqual(row.effectiveCheckedAt(for: row.windows[0]), checked)
        XCTAssertEqual(row.effectiveCheckedAt(for: row.windows[1]), captured)
        let local = QuotaWindow(row.windows[1])
        XCTAssertEqual(local.observedAt, captured)
        XCTAssertEqual(local.observationSource, "codexSession")
        let restored = try JSONDecoder().decode(QuotaWindow.self, from: JSONEncoder().encode(local))
        XCTAssertEqual(RelayWindow(restored), row.windows[1])
    }

    func testLegacyReaderCanReadUsageWithObservationMetadata() throws {
        struct LegacyEnvelope: Decodable {
            struct Row: Decodable {
                struct Window: Decodable {
                    let id: String
                    let used: Double
                }
                let windows: [Window]
            }
            let providers: [Row]
        }
        let wire = try envelope(observedAt: checked.addingTimeInterval(30)).encoded()
        let legacy = try RelayEnvelope.decoder.decode(LegacyEnvelope.self, from: wire)
        let session = try XCTUnwrap(legacy.providers.first?.windows.first { $0.id == "session" })
        XCTAssertEqual(session.used, 12)
    }

    func testFullChecksKeepLegacyWireShapeAndFallbackOrder() throws {
        let wire = try envelope().encoded()
        let json = String(decoding: wire, as: UTF8.self)
        XCTAssertFalse(json.contains("observedAt"))
        XCTAssertFalse(json.contains("observationSource"))
        var row = try XCTUnwrap(RelayEnvelope.decode(wire).providers.first)
        let window = try XCTUnwrap(row.windows.last)
        XCTAssertNil(window.observedAt)
        XCTAssertNil(window.observationSource)
        XCTAssertEqual(row.effectiveCheckedAt(for: window), checked)
        row.checkedAt = nil
        XCTAssertEqual(row.effectiveCheckedAt(for: window), checked.addingTimeInterval(-120))
        row.fetchedAt = nil
        XCTAssertNil(row.effectiveCheckedAt(for: window))
    }

    func testOlderObservationIsNotAdvancedAndInvalidDatesFallBack() throws {
        let earlier = checked.addingTimeInterval(-600)
        let row = try XCTUnwrap(envelope(observedAt: earlier).providers.first)
        var window = try XCTUnwrap(row.windows.last)
        XCTAssertEqual(row.effectiveCheckedAt(for: window), earlier)
        for invalid in [Date.distantFuture, .distantPast, Date(timeIntervalSince1970: .nan)] {
            window.observedAt = invalid
            XCTAssertEqual(row.effectiveCheckedAt(for: window), checked)
        }
    }

    @MainActor
    func testObservationMetadataAloneDoesNotScheduleOrSendDuringLiveActivity() async throws {
        let suite = TestDefaults.make(owner: "relayObservation", index: 0)
        defer { TestDefaults.remove(suite.name) }
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: suite.defaults, cloud: cloud)
        var first = try envelope()
        let now = first.checkedAt
        first.live = RelayLive(until: now.addingTimeInterval(150))
        await publisher.publish(first, now: now)
        XCTAssertEqual(cloud.envelopes.count, 1)
        publisher.noteActivity(now: now)
        var update = first
        for tick in [60.0, 90.0] {
            let date = now.addingTimeInterval(tick)
            update.checkedAt = date
            update.providers[0].windows[1].observedAt = date
            update.providers[0].windows[1].observationSource = "codexSession"
            XCTAssertEqual(update.materialHash, first.materialHash)
            XCTAssertNil(publisher.nextPublishDate(update, now: date))
            await publisher.publish(update, now: date)
            XCTAssertEqual(cloud.envelopes.count, 1)
        }
        update.providers[0].windows[1].used += 1
        await publisher.publish(update, now: update.checkedAt)
        XCTAssertEqual(cloud.envelopes.count, 2)
    }
}
