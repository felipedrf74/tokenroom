import SwiftUI
import UIKit
import XCTest
@testable import TokenroomMobile

@MainActor
final class UsageVisitTests: XCTestCase {
    private struct Screen: View {
        let store: MobileStore
        @State private var path: [String] = []

        var body: some View { UsageView(store: store, path: $path) }
    }

    @Observable
    final class Tab {
        var isUsage = true
    }

    private struct Tabs: View {
        let store: MobileStore
        @Bindable var tab: Tab

        var body: some View {
            TabView(selection: $tab.isUsage) {
                SwiftUI.Tab("Usage", systemImage: "gauge", value: true) { Screen(store: store) }
                SwiftUI.Tab("News", systemImage: "newspaper", value: false) { Text("Elsewhere") }
            }
        }
    }

    private var folder = URL.temporaryDirectory
    private let names = ["Plan A", "Plan B", "Plan C", "Plan D", "Plan E"]

    private func makeStore(_ used: [Double]?, sample: Bool = false) throws -> MobileStore {
        let suite = "tokenroom.tests.\(Self.self).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.folder = folder
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        if let used { try save(used) }
        if sample { defaults.set(true, forKey: "sampleMode") }
        return MobileStore(
            defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys, directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in }, platformEffects: .inert, launchDefaults: defaults, sessions: nil
        )
    }

    private func save(_ used: [Double], checked: Date = .now) throws {
        let ids = ["claude", "openai", "cursor", "copilot", "devin"]
        let items = used.enumerated().map { index, used in
            ReadingCache.Item(provider: RelayProvider(
                id: ids[index], name: names[index], shortName: names[index], monogram: "P", tint: "#D97757", state: "live",
                checkedAt: checked, fetchedAt: checked, primaryWindowID: "weekly",
                windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: checked.addingTimeInterval(3600), periodSec: 7 * 86_400)]
            ), source: "Mac", origin: .mac)
        }
        try ReadingCache(savedAt: checked, isSample: false, items: items).save(to: folder.appendingPathComponent(ReadingCache.fileName))
    }

    func testNewNumbersLeaveThePlansWhereTheyWereUntilOneReachesItsLimit() async throws {
        let store = try makeStore([10, 30, 90])
        let screen = try await HostedScreen(Screen(store: store))
        defer { screen.close() }
        let first = try await HostedScreen.eventually { screen.tiles(self.names).count == 3 ? screen.tiles(self.names) : nil }
        XCTAssertEqual(first, ["Plan C", "Plan A", "Plan B"], "Needs attention, then the calm ones by room")

        try save([60, 30, 90, 5], checked: .now.addingTimeInterval(1))
        await store.refresh(force: true)
        let second = try await HostedScreen.eventually { screen.tiles(self.names).count == 4 ? screen.tiles(self.names) : nil }
        XCTAssertEqual(second, ["Plan C", "Plan A", "Plan B", "Plan D"])

        try save([60, 100, 90, 5], checked: .now.addingTimeInterval(2))
        await store.refresh(force: true)
        let third = try await HostedScreen.eventually { screen.tiles(self.names).first == "Plan B" ? screen.tiles(self.names) : nil }
        XCTAssertEqual(third, ["Plan B", "Plan C", "Plan A", "Plan D"])
    }

    func testPullingToRefreshWithNothingNewKeepsHoldingTheOrder() async throws {
        let store = try makeStore([10, 30, 90])
        let screen = try await HostedScreen(Screen(store: store))
        defer { screen.close() }
        let first = try await HostedScreen.eventually { screen.tiles(self.names).count == 3 ? screen.tiles(self.names) : nil }
        XCTAssertEqual(first, ["Plan C", "Plan A", "Plan B"])

        let scroll = try XCTUnwrap(screen.elements.compactMap { $0 as? UIScrollView }.first)
        try XCTUnwrap(scroll.refreshControl).sendActions(for: .valueChanged)
        try await Task.sleep(for: .milliseconds(500))

        try save([60, 30, 90, 5], checked: .now.addingTimeInterval(2))
        await store.refresh(force: true)
        let after = try await HostedScreen.eventually { screen.tiles(self.names).count == 4 ? screen.tiles(self.names) : nil }
        XCTAssertEqual(after, ["Plan C", "Plan A", "Plan B", "Plan D"])
    }

    func testUrgentPlansStayVisibleAcrossVisitsAlongsideReadyPlans() async throws {
        let tight = try await HostedScreen(Screen(store: try makeStore([91, 92, 93, 94])))
        let all = try await HostedScreen.eventually { tight.tiles(self.names).count == 4 ? tight.tiles(self.names) : nil }
        XCTAssertEqual(all, ["Plan D", "Plan C", "Plan B", "Plan A"], "Nothing is ready to use, so nothing is hidden")
        XCTAssertFalse(tight.labels.contains { $0.hasPrefix("Show ") })
        tight.close()

        let tab = Tab()
        let screen = try await HostedScreen(Tabs(store: try makeStore([91, 92, 93, 94, 10]), tab: tab))
        defer { screen.close() }
        let shown = try await HostedScreen.eventually { screen.tiles(self.names).count == 5 ? screen.tiles(self.names) : nil }
        XCTAssertEqual(shown, ["Plan D", "Plan C", "Plan B", "Plan A", "Plan E"])
        XCTAssertFalse(screen.labels.contains { $0.hasPrefix("Show ") })
        tab.isUsage = false
        let elsewhere = try await screen.shows("Elsewhere")
        XCTAssertTrue(elsewhere)
        tab.isUsage = true
        let returned = try await HostedScreen.eventually { screen.tiles(self.names).count == 5 ? screen.tiles(self.names) : nil }
        XCTAssertEqual(returned, shown)
    }

    func testOrbitAdaptsToWidthAndLargerType() {
        XCTAssertEqual(UsageView.columns(width: 696, size: .large, dense: true), 4)
        XCTAssertEqual(UsageView.columns(width: 696, size: .large, dense: false), 3)
        XCTAssertEqual(UsageView.columns(width: 358, size: .large, dense: true), 3)
        XCTAssertEqual(UsageView.columns(width: 320, size: .large, dense: true), 2)
        XCTAssertEqual(UsageView.columns(width: 696, size: .accessibility1, dense: true), 1)
    }

    func testTurningSampleDataOffRanksTheRealPlans() async throws {
        let store = try makeStore([10, 30, 90], sample: true)
        let screen = try await HostedScreen(Screen(store: store))
        defer { screen.close() }
        let banner = try await screen.shows("Sample data, not your usage")
        XCTAssertTrue(banner)
        store.sampleMode = false
        try save([10, 30, 90], checked: .now.addingTimeInterval(1))
        await store.refresh(force: true)
        let shown = try await HostedScreen.eventually { screen.tiles(self.names).count == 3 ? screen.tiles(self.names) : nil }
        XCTAssertEqual(shown, ["Plan C", "Plan A", "Plan B"])
    }

    func testTheEmptyScreenPullsToRefresh() async throws {
        let screen = try await HostedScreen(Screen(store: try makeStore(nil)))
        defer { screen.close() }
        let empty = try await screen.shows("No readings yet")
        XCTAssertTrue(empty)
        let scrollers = screen.elements.compactMap { $0 as? UIScrollView }
        XCTAssertFalse(scrollers.isEmpty)
        XCTAssertTrue(scrollers.allSatisfy { $0.refreshControl != nil }, "Nothing scrolls over the view that refreshes")
    }

    func testANameBreaksOnlyBetweenWords() {
        XCTAssertEqual(TileName.lines("OpenRouter"), [["OpenRouter"]])
        XCTAssertEqual(TileName.lines("X Subscription"), [["X Subscription"], ["X", "Subscription"]])
        XCTAssertEqual(
            TileName.lines("Vercel AI Gateway"),
            [["Vercel AI Gateway"], ["Vercel AI", "Gateway"], ["Vercel", "AI", "Gateway"]]
        )
    }

    func testOneMoreLimitIsSingular() {
        XCTAssertEqual(PlanLines.moreLimits(1), "1 more limit")
        XCTAssertEqual(PlanLines.moreLimits(2), "2 more limits")
    }
}
