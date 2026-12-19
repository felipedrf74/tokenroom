import XCTest
@testable import Tokenroom

final class XSubscriptionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ provider: Provider, _ used: Double, kind: WindowKind = .weekly) throws -> RelayProvider {
        let window = QuotaWindow(id: "main", kind: kind, title: "Usage", usedPercent: used, resetsAt: now.addingTimeInterval(3600))
        let snapshot = try QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: now)
        return RelayProvider(provider: provider, status: .live(snapshot), checkedAt: now)
    }

    func testWeeklyCursorSeatsUseIncludedTotalEvenWhenZero() throws {
        for percent in [0, 27] {
            let data = Data("""
            {"billingCycleStart":"1800000000000","billingCycleEnd":"1800604800000",
             "planUsage":{"autoPercentUsed":19,"apiPercentUsed":98,"totalPercentUsed":\(percent)}}
            """.utf8)
            let result = try CursorParser.snapshot(from: data)
            XCTAssertEqual(result.windows.map(\.kind), [.weekly])
            XCTAssertEqual(result.usedPercent, Double(percent))
        }
        let missing = Data(#"{"billingCycleStart":"1800000000000","billingCycleEnd":"1800604800000","planUsage":{"apiPercentUsed":98}}"#.utf8)
        XCTAssertThrowsError(try CursorParser.snapshot(from: missing))
    }

    func testChosenSourceIsTheOnlyWeeklyMeterAndKeepsItsWindowsAndAge() throws {
        var chosen = try reading(.grok, 17)
        chosen.state = "stale"
        chosen.windows.append(RelayWindow(id: "extra", kind: "pool", title: "Extra", used: 4, resetsAt: nil))
        let raw = try [chosen, reading(.grokBot, 90), reading(.cursor, 38), reading(.xaiOrg, 11)]
        var source = RelayEnvelope(producer: "mac", appVersion: "", checkedAt: now, providers: raw)
        XCTAssertEqual(source.usageProviders, raw)
        source.sharedXSource = Provider.grok.rawValue
        let wire = try RelayEnvelope.decode(source.encoded())
        XCTAssertEqual(wire.providers, raw)
        let items = ReadingAssembler.assemble(sources: [.init(id: "mac", label: "Mac", envelope: wire)], histories: [:], now: now).connected
        XCTAssertEqual(Set(items.map(\.id)), ["grok", "xaiOrg"])
        let plan = try XCTUnwrap(items.reading(for: "cursor", provider: \.provider))
        XCTAssertEqual(plan.provider.name, XSubscription.name)
        XCTAssertEqual(plan.provider.state, "stale")
        XCTAssertEqual(plan.provider.checkedAt, chosen.checkedAt)
        XCTAssertEqual(plan.provider.windows, chosen.windows)
        XCTAssertEqual(plan.sourceID, "mac")
    }

    func testMonthlyOrMissingSelectedSourceLeavesTheOtherPlansAlone() throws {
        let input = try [reading(.cursor, 25, kind: .billingCycle), reading(.grokBot, 81)]
        for source in [Provider.cursor, .grok] {
            XCTAssertEqual(XSubscription.presenting(input, using: source, provider: \.self), input)
        }
    }

    func testExplicitSeparatePlansOnPhoneOverridesMacGrouping() throws {
        let mac = RelayEnvelope(producer: "mac", appVersion: "", checkedAt: now,
                                providers: try [reading(.cursor, 11), reading(.grok, 88)], sharedXSource: "grok")
        let phone = RelayEnvelope(producer: "iphone", appVersion: "", checkedAt: now, providers: [], sharedXSource: "separate")
        let entries = RelayMerge.entries(from: [.init(id: "mac", label: "Mac", envelope: mac, kind: .mac),
                                               .init(id: "phone", label: "Phone", envelope: phone, kind: .thisPhone)], now: now)
        XCTAssertEqual(Set(entries.map(\.id)), ["cursor", "grok"])
        XCTAssertTrue(entries.allSatisfy { $0.provider.sharedXConnections == nil })
    }

    func testExistingCursorCycleLinksFollowOnlyTheWeeklyPool() throws {
        let plan = XSubscription.presenting(try [reading(.cursor, 12), reading(.grok, 15)], using: .grok, provider: \.self)[0]
        XCTAssertEqual(plan.linkedWindow(providerID: "cursor", windowID: "cycle"), plan.primaryWindow)
        XCTAssertNil(plan.linkedWindow(providerID: "cursor", windowID: "other-models"))
    }

    func testAlternateSourceRetainsBuildSpendingAndResolvesExistingWindows() throws {
        var build = try reading(.grok, 90)
        build.windows.append(RelayWindow(id: "on-demand", kind: "pool", title: "Extra", used: 85))
        let rows = XSubscription.presenting(try [build, reading(.cursor, 12)], using: .cursor, provider: \.self)
        XCTAssertEqual(rows.map(\.name), [XSubscription.extraName, XSubscription.name])
        XCTAssertEqual(rows[0].windows.map(\.id), ["on-demand"])
        let combined = XSubscription.presenting([build], using: .grok, provider: \.self)
        let paid = try XCTUnwrap(combined.reading(for: XSubscription.extraRoute, provider: \.self))
        XCTAssertEqual(paid.windows.map(\.id), ["on-demand"])
        XCTAssertNil(paid.sharedXConnections)
        XCTAssertEqual(rows.reading(for: "grok", provider: \.self)?.id, "cursor")
        XCTAssertEqual(rows.reading(for: XSubscription.extraRoute, provider: \.self)?.id, "grok")
        XCTAssertEqual(rows.reading(for: "grok", windowID: "primary", provider: \.self)?.id, "cursor")
        XCTAssertEqual(rows.reading(for: "grok", windowID: "on-demand", provider: \.self)?.id, "grok")
    }

    func testGrokExtraKeepsTheSameRiskWhenOpenedOnItsOwn() throws {
        let week: TimeInterval = 7 * 86400
        let reset = now.addingTimeInterval(0.8 * week)
        let primary = QuotaWindow(id: "primary", kind: .weekly, title: "Weekly", usedPercent: 12, resetsAt: reset)
        let extra = QuotaWindow(id: "on-demand", kind: .pool, title: "Extra", usedPercent: 85, resetsAt: reset)
        let snapshot = try QuotaSnapshot.headlined(by: [primary, extra], provider: .grok, fetchedAt: now)
        let status = ProviderStatus.live(snapshot)
        let summary = RelayProvider(provider: .grok, status: status, checkedAt: now)
        let detail = try XCTUnwrap(summary.grokExtraReading)
        let menu = RelayProvider(provider: .grok, status: status.showingGrokExtra, checkedAt: now)
        func tone(_ provider: RelayProvider) throws -> PaceTone {
            let window = try XCTUnwrap(provider.windows.first { $0.id == "on-demand" })
            let pace = UsageRanking.pace(for: window, in: provider, history: nil, now: now)
            return provider.paceTone(for: window, pace: pace, now: now)
        }
        let risk = try tone(summary)
        XCTAssertEqual(risk.color(), TokenroomTokens.usageCritical)
        for isolated in [detail, menu] {
            XCTAssertEqual(isolated.primaryWindow?.periodSec, week)
            XCTAssertEqual(try tone(isolated), risk)
        }
        var independent = summary
        independent.windows[1].resetsAt = reset.addingTimeInterval(3600)
        XCTAssertNil(independent.grokExtraReading?.primaryWindow?.periodSec)
        independent.windows[1].periodSec = 18000
        XCTAssertEqual(independent.grokExtraReading?.primaryWindow?.periodSec, 18000)
    }

    func testSharedThresholdUsesSameCloudClaimAcrossConnections() throws {
        func threshold(_ connection: Provider) throws -> UsageAlert {
            let before = try reading(connection, 75)
            let current = XSubscription.presenting(try [reading(connection, 85)], using: connection, provider: \.self)[0]
            return try XCTUnwrap(AlertRules.alerts(previous: before, current: current, preferences: AlertPreferences(), now: now)
                .first { $0.kind == .threshold })
        }
        let build = try XCTUnwrap(AlertDeliveryCoordinator.scope(for: threshold(.grok)))
        let cursor = try XCTUnwrap(AlertDeliveryCoordinator.scope(for: threshold(.cursor)))
        XCTAssertEqual(build.recordName, cursor.recordName)
        XCTAssertEqual(build.reset, cursor.reset)
    }

    func testPhoneCanChooseAcrossCollectorsWithoutCombiningPercentages() throws {
        let mac = RelayEnvelope(producer: "mac", appVersion: "", checkedAt: now, providers: try [reading(.cursor, 11), reading(.grok, 88)])
        let phone = RelayEnvelope(producer: "iphone", appVersion: "", checkedAt: now, providers: try [reading(.grokBot, 31)], sharedXSource: "cursor")
        let entries = RelayMerge.entries(from: [.init(id: "mac", label: "Mac", envelope: mac, kind: .mac),
                                               .init(id: "phone", label: "Phone", envelope: phone, kind: .thisPhone)], now: now)
        XCTAssertEqual(entries.map(\.provider.id), ["cursor"])
        XCTAssertEqual(entries.first?.provider.primaryWindow?.used, 11)
        XCTAssertEqual(entries.first?.sourceID, "mac")
        let watch = RelayMerge.entries(from: [.init(id: "mac", label: "Mac", envelope: mac, kind: .mac),
                                               .init(id: "phone", label: "Phone", envelope: phone, kind: .otherPhone)], now: now)
        XCTAssertEqual(watch.map(\.provider), entries.map(\.provider))
    }
}
