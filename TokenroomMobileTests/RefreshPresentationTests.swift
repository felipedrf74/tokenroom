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
        return MobileStore.Reading(.init(provider: provider, source: "Mac", origin: .mac), now: now)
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
