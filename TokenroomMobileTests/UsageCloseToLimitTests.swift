import SwiftUI
import UIKit
import XCTest
@testable import TokenroomMobile

@MainActor
final class UsageCloseToLimitTests: XCTestCase {
    @MainActor private struct Element {
        let object: NSObject
        var label: String { object.accessibilityLabel ?? "" }
        var value: String { object.accessibilityValue ?? "" }
        var hint: String { object.accessibilityHint ?? "" }
        var text: String { label + " " + value }
    }

    private struct Screen: View {
        let store: MobileStore
        @State private var path: [String] = []

        var body: some View {
            UsageView(store: store, path: $path)
                .environment(\.mobileAllowsExternalEffects, false)
                .environment(\.accessibilityEnabled, true)
        }
    }

    private static let rowHint = UsageLayout.hint
    private static let tileValue = "Close to a limit"
    private static let runOut = "Runs out"

    private func elements(under root: NSObject) -> [Element] {
        var seen: Set<ObjectIdentifier> = []
        var found: [Element] = []
        var pending = [root]
        while let object = pending.popLast() {
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            found.append(Element(object: object))
            if let children = object.accessibilityElements {
                pending += children.compactMap { $0 as? NSObject }
            } else {
                let count = object.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    pending += (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
                }
            }
            if let view = object as? UIView { pending += view.subviews }
        }
        return found
    }

    private func row(_ name: String, in elements: [Element]) -> Element? {
        elements.first { $0.hint == Self.rowHint && $0.label.contains(name) }
    }

    private func tile(_ name: String, in elements: [Element]) -> Element? {
        elements.first { $0.value.contains(Self.tileValue) && $0.label.contains(name) }
    }

    private func eventually<Value>(within seconds: Double = 5, _ read: () -> Value?) async throws -> Value? {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while true {
            if let value = read() { return value }
            guard ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func testWeeklyBalanceIsSpokenInTheLimitRowAndTileAlongsideTheSession() async throws {
        let now = Date.now
        let reset = now.addingTimeInterval(3 * 86_400)
        let provider = RelayProvider(
            id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: "live",
            checkedAt: now, fetchedAt: now, primaryWindowID: "weekly",
            windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 38, resetsAt: reset, periodSec: 7 * 86_400),
                RelayWindow(id: "session", kind: "session", title: "Session", used: 12, resetsAt: now.addingTimeInterval(3600), periodSec: 5 * 3600),
                RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly", used: 100, resetsAt: reset, periodSec: 7 * 86_400),
            ]
        )
        let reading = MobileStore.Reading(ReadingCache.Item(provider: provider, source: "Mac", origin: .mac))
        let board = UsageBoard([(provider, reading.history, reading.source, reading.origin)], showsAllClose: false, now: now)
        let plan = try XCTUnwrap(board.plans.first)
        let screen = VStack {
            AttentionRow(reading: reading, plan: plan, date: now)
            UsageTileView(reading: reading, plan: plan, date: now)
        }
        .environment(\.mobileAllowsExternalEffects, false)
        .environment(\.accessibilityEnabled, true)
        let scene = try await eventually { UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first }
        let window = UIWindow(windowScene: try XCTUnwrap(scene))
        window.rootViewController = UIHostingController(rootView: screen)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let spoken = try await eventually {
            let spoken = self.elements(under: window).filter { $0.hint == Self.rowHint && $0.label.contains("Claude") }.map(\.text)
            return spoken.count == 2 ? spoken : nil
        }
        let readings = try XCTUnwrap(spoken)
        for text in readings {
            XCTAssertTrue(text.contains("Fable weekly"), text)
            XCTAssertTrue(text.contains("Weekly 62% left"), text)
            XCTAssertTrue(text.contains("5-hour"), text)
            XCTAssertTrue(text.contains("88% left"), text)
            XCTAssertTrue(text.contains("Fable weekly 0% left"), text)
            XCTAssertTrue(text.contains(Self.tileValue), text)
        }
    }

    func testShowMoreMovesTheFifthRunOutFromItsTileToItsRowInTheAccessibilityTree() async throws {
        let now = Date.now
        let checked = now.addingTimeInterval(-120)
        let plans: [(id: String, name: String)] = [
            ("claude", "Plan A"), ("openai", "Plan B"), ("cursor", "Plan C"), ("grok", "Plan D"), ("copilot", "Plan E"),
        ]
        let names = plans.map(\.name)
        let fifth = names[4]
        let more = "Show \(plans.count - UsageGroups.attentionLimit) more"
        let ready = "Plan F"
        let items = (plans + [("zai", ready)]).enumerated().map { index, plan in
            ReadingCache.Item(provider: RelayProvider(
                id: plan.id, name: plan.name, shortName: plan.name, monogram: "P", tint: "#D97757", state: "live",
                checkedAt: checked, fetchedAt: checked, primaryWindowID: "weekly",
                windows: [RelayWindow(
                    id: "weekly", kind: "weekly", title: "Weekly", used: index < plans.count ? 90 - Double(index) : 10,
                    resetsAt: now.addingTimeInterval(3 * 86_400), periodSec: 7 * 86_400,
                    pace: index < plans.count ? RelayPace(runsOutAt: now.addingTimeInterval(Double(index + 2) * 3600)) : nil
                )]
            ), source: "Mac", origin: .mac)
        }

        let suite = "tokenroom.tests.\(Self.self).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try ReadingCache(savedAt: checked, isSample: false, items: items).save(to: folder.appendingPathComponent(ReadingCache.fileName))
        let store = MobileStore(
            defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in XCTFail("This fixture must not schedule a real notification") },
            allowsExternalEffects: false, platformEffects: .inert, launchDefaults: defaults, sessions: nil
        )
        XCTAssertEqual(store.readings.map(\.provider.name), names + [ready], "The store shows the readings saved for it")

        let scene = try await eventually { UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first }
        let windowScene = try XCTUnwrap(scene, "The test host has no window scene to show Usage in")
        let window = UIWindow(windowScene: windowScene)
        window.frame = windowScene.coordinateSpace.bounds
        let hosting = UIHostingController(rootView: Screen(store: store))
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        hosting.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }

        let found = try await eventually { self.elements(under: window).first { $0.label.contains(more) } }
        let labelled = elements(under: window).filter { !$0.label.isEmpty }.count
        let disclosure = try XCTUnwrap(found, "No \"\(more)\" among the \(labelled) labelled elements the hosted Usage screen vends in this process")

        let collapsed = elements(under: window)
        XCTAssertEqual(names.filter { row($0, in: collapsed) != nil }, Array(names.prefix(UsageGroups.attentionLimit)),
                       "Collapsed, Needs attention lists the three most urgent plans")
        for name in names.prefix(UsageGroups.attentionLimit) {
            XCTAssertEqual(tile(name, in: collapsed)?.text.contains(Self.runOut), true, "\(name) says when it runs out")
            XCTAssertEqual(tile(name, in: collapsed)?.label.lowercased().contains("resets"), true, "\(name) says when it resets")
            XCTAssertEqual(collapsed.filter { $0.hint == Self.rowHint && $0.label.contains(name) }.count, 1, "\(name) is shown once")
        }
        XCTAssertNil(row(fifth, in: collapsed), "The fifth plan waits behind \"\(more)\"")

        XCTAssertTrue(disclosure.object.accessibilityActivate(), "\"\(more)\" takes the activation")

        let shown = try await eventually { self.row(fifth, in: self.elements(under: window)) }
        XCTAssertEqual(shown?.text.contains(Self.runOut), true, "Expanded, the fifth plan has a row with its run-out")

        let expanded = elements(under: window)
        XCTAssertEqual(names.filter { tile($0, in: expanded) != nil }, names, "Every plan is marked close to a limit")
        for name in names {
            XCTAssertEqual(expanded.filter { $0.hint == Self.rowHint && $0.label.contains(name) }.count, 1, "\(name) is shown once")
        }
        XCTAssertFalse(expanded.contains { $0.label.contains(more) }, "\"\(more)\" goes once every row is shown")
    }
}
