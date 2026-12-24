import XCTest
@testable import TokenroomMobile

@MainActor
final class RefreshPresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func reading() -> MobileStore.Reading {
        let provider = RelayProvider(
            id: "openai", name: "Plan", shortName: "Plan", monogram: "P", tint: "#D97757",
            state: "stale", checkedAt: now.addingTimeInterval(-14_400),
            windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 30, resetsAt: nil)]
        )
        return MobileStore.Reading(.init(provider: provider, source: "Mac", origin: .mac))
    }

    func testPackageTimeIsSeparateFromProviderCheckAndCloudConfirmation() {
        var item = reading()
        item.collectorSeenAt = now.addingTimeInterval(-10_800)
        item.cloudConfirmedAt = now.addingTimeInterval(-10_200)
        let generated = "Your Mac created this update 3h ago."
        XCTAssertEqual(RefreshPresentation(reading: item, note: nil, now: now).staleCause, generated)

        item.cloudConfirmedAt = now
        XCTAssertEqual(RefreshPresentation(reading: item, note: nil, now: now).staleCause,
                       generated + " No newer update was found in iCloud.")
        item.origin = .otherPhone
        item.cloudConfirmedAt = nil
        XCTAssertEqual(RefreshPresentation(reading: item, note: nil, now: now).staleCause,
                       "Your other iPhone created this update 3h ago.")
        item.origin = .thisPhone
        XCTAssertNil(RefreshPresentation(reading: item, note: nil, now: now).staleCause)
    }

    func testRefreshKeepsProviderWarningWithoutRepeatingIt() {
        var item = reading()
        let warning = "Couldn't refresh. Try again later."
        item.provider.message = warning
        item.collectorSeenAt = now.addingTimeInterval(-7_200)
        let waiting = "Mac answered · waiting for a new check"
        let feedback = RefreshPresentation(reading: item, note: waiting, now: now)
        XCTAssertEqual(feedback.staleCause, warning + " Your Mac created this update 2h ago.")
        XCTAssertEqual(feedback.note, waiting)
        XCTAssertEqual(feedback.tileValue(freshness: "Stale", isClose: true, timingProbe: []),
                       "Stale, Close to a limit, " + waiting)
        let duplicate = RefreshPresentation(reading: item, note: warning, now: now)
        XCTAssertNil(duplicate.note)
        XCTAssertEqual(duplicate.tileValue(freshness: "Stale", isClose: false, timingProbe: []), "Stale")
    }

    func testRoutineAgeIsNotRepeatedAndSamplesDoNotClaimRefreshes() {
        var item = reading()
        item.provider.message = ReadingFreshness.staleMessage(checked: now.addingTimeInterval(-14_400), now: now)
        XCTAssertNil(RefreshPresentation(reading: item, note: nil, now: now).staleCause)
        item.provider.state = "live"
        item.provider.checkedAt = now
        item.provider.message = nil
        let unchanged = "Checked · unchanged"
        XCTAssertEqual(RefreshPresentation(reading: item, note: unchanged, now: now).note, unchanged)
        item.source = SampleData.sourceLabel
        XCTAssertNil(RefreshPresentation(reading: item, note: unchanged, now: now).note)
    }

    func testAnOldReadingIsLastKnownEverywhereAndNeverALimitReached() throws {
        var item = reading()
        let reset = now.addingTimeInterval(86_400)
        item.provider.windows = [
            RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 100, resetsAt: reset),
            RelayWindow(id: "session", kind: "session", title: "Session", used: 40, resetsAt: now.addingTimeInterval(3600)),
        ]
        let board = UsageBoard([(item.provider, item.history, item.source, item.origin)], showsAllClose: true, now: now)
        let plan = try XCTUnwrap(board.plans.first), lead = try XCTUnwrap(plan.summary.lead)
        let lines = PlanLines(provider: item.provider, plan: plan, date: now)
        XCTAssertNil(lines.warning(lead, prominent: true))
        XCTAssertEqual(PlanLines.spoken(lead), "Weekly 0% left at last check, 100% used")
        XCTAssertEqual(PlanLines.spokenAmount(try XCTUnwrap(plan.summary.others.first)), "60% left at last check, 40% used")
        XCTAssertFalse(lines.spokenOther(lead).contains("limit reached"))
        for message in [nil, "Couldn't refresh.", ReadingFreshness.staleMessage(checked: now.addingTimeInterval(-14_400), now: now)] {
            item.provider.message = message
            let origin = PlanOrigin(reading: item, date: now)
            XCTAssertEqual(origin.text, "From your Mac · last known 4h ago")
            XCTAssertEqual(origin.spoken, "From your Mac · last known 4h ago")
        }
    }

    func testTheDeviceStaysVisibleWhenOriginsAreMixedEvenIfItWentSilent() {
        var item = reading()
        item.origin = .otherPhone
        let silence = "Your other iPhone created this update 4h ago."
        XCTAssertEqual(PlanOrigin(reading: item, date: now, showsOrigin: true, silence: silence).text, "From your other iPhone · last known 4h ago")
        XCTAssertEqual(PlanOrigin(reading: item, date: now, showsOrigin: false, silence: silence).text, "Last known 4h ago")
        XCTAssertEqual(PlanOrigin(reading: item, date: now, showsOrigin: false).text, "Last known 4h ago")
        item.provider.state = "live"
        item.provider.checkedAt = now.addingTimeInterval(-120)
        XCTAssertEqual(PlanOrigin(reading: item, date: now, showsOrigin: true).text, "From your other iPhone · checked 2m ago")
    }

    func testPlentyLeftIsNotCalledOnPace() throws {
        func verdict(used: Double) throws -> String {
            PlanLines.verdict(try XCTUnwrap(Pace.evaluate(used: used, kind: .weekly, resetsAt: now.addingTimeInterval(3.5 * 86_400), now: now)))
        }
        XCTAssertEqual(try verdict(used: 18), "Plenty left")
        XCTAssertEqual(try verdict(used: 50), "On pace")
        XCTAssertEqual(try verdict(used: 70), "Ahead of pace")
    }

    func testAPlanThatNeedsAttentionSaysHowLittleIsLeft() throws {
        func status(used: Double, elapsed: Double) throws -> String {
            var provider = reading().provider
            provider.state = "live"
            provider.checkedAt = now
            provider.windows = [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: now.addingTimeInterval((1 - elapsed) * 7 * 86_400))]
            let board = UsageBoard([(provider, [:], "Mac", .mac)], showsAllClose: true, now: now)
            let lead = try XCTUnwrap(board.plans.first?.summary.lead)
            return PlanLines.closeVerdict(lead, try XCTUnwrap(lead.pace))
        }
        XCTAssertEqual(try status(used: 83, elapsed: 0.82), "17% left, on pace")
        XCTAssertEqual(try status(used: 82, elapsed: 0.97), "18% left, should last")
        XCTAssertEqual(try status(used: 85, elapsed: 0.6), "15% left, ahead of pace")
        XCTAssertEqual(try status(used: 40, elapsed: 0.4), "On pace", "A plan with room only says its pace")
    }

    func testThePlanPageNamesTheMacThatReadIt() {
        var item = reading()
        item.source = "Studio Mac"
        XCTAssertEqual(PlanOrigin(reading: item, date: now, namesDevice: true).text, "From Studio Mac · last known 4h ago")
        XCTAssertEqual(PlanOrigin(reading: item, date: now).text, "From your Mac · last known 4h ago")
        item.source = "Mac"
        XCTAssertEqual(PlanOrigin(reading: item, date: now, namesDevice: true).text, "From your Mac · last known 4h ago")
        item.origin = .otherPhone
        XCTAssertEqual(PlanOrigin(reading: item, date: now, namesDevice: true).text, "From your other iPhone · last known 4h ago")
    }

    func testLimitDatesAppearOnlyWhenDistinctFromTheProviderDate() {
        var provider = reading().provider
        var window = provider.windows[0]
        XCTAssertNil(RefreshPresentation.distinctCheck(for: window, in: provider))
        window.observedAt = provider.checkedAt
        XCTAssertNil(RefreshPresentation.distinctCheck(for: window, in: provider))
        for offset in [-18_000.0, -600.0] {
            let observed = now.addingTimeInterval(offset)
            window.observedAt = observed
            XCTAssertEqual(RefreshPresentation.distinctCheck(for: window, in: provider), observed)
        }
        provider.checkedAt = nil
        provider.fetchedAt = window.observedAt
        XCTAssertNil(RefreshPresentation.distinctCheck(for: window, in: provider))
        window.observedAt = .distantFuture
        XCTAssertNil(RefreshPresentation.distinctCheck(for: window, in: provider))
    }
}
