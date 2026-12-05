import AppKit
import SwiftUI
import XCTest
@testable import Tokenroom

/// P0 Invariant #1 (AGENTS.md): The menu bar extra and popover never crash, collapse to zero,
/// or overflow unboundedly across styles and 0/1/5/19 providers. Never touches NSStatusBar.system.
@MainActor
final class MenuBarPopoverSmokeTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach(TestDefaults.remove)
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        suites = []
        folders = []
        super.tearDown()
    }

    private func makeDefaults(enabled: [Provider], style: PopoverStyle) -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        defaults.set(enabled.map(\.rawValue), forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue), forKey: "knownProviders")
        defaults.set(style.rawValue, forKey: "popoverStyle")
        return defaults
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func sampleMeter(_ provider: Provider, used: Double, stale: Bool = false, placeholder: Bool = false, awaiting: Bool = false) -> MenuMeter {
        MenuMeter(
            provider: provider,
            valueText: "\(Int(used.rounded()))",
            remaining: max(0, 100 - used),
            usedPercent: used,
            isStale: stale,
            isPlaceholder: placeholder,
            isAwaitingReading: awaiting,
            windowLabel: "Weekly"
        )
    }

    func testMenuBarLabelFittingSizeStaysFiniteAndBoundedAcrossStylesAndProviderCounts() {
        let all = Provider.allCases
        let cases: [(String, [MenuMeter])] = [
            ("empty", []),
            ("one-live", [sampleMeter(.claude, used: 42)]),
            ("five-mixed", [
                sampleMeter(.claude, used: 100),
                sampleMeter(.openai, used: 84, stale: true),
                sampleMeter(.cursor, used: 0, placeholder: true),
                sampleMeter(.grok, used: 50, awaiting: true),
                sampleMeter(.copilot, used: 12),
            ]),
            ("all-19", all.enumerated().map { idx, provider in
                sampleMeter(provider, used: Double((idx * 17) % 101), stale: idx.isMultiple(of: 4))
            }),
        ]

        for style in MenuBarStyle.allCases {
            for (label, meters) in cases {
                let host = NSHostingView(rootView: MenuBarLabel(meters: meters, style: style))
                host.layoutSubtreeIfNeeded()
                let size = host.fittingSize
                XCTAssertTrue(size.width.isFinite && size.height.isFinite, "\(style)/\(label) produced non-finite size \(size)")
                XCTAssertGreaterThan(size.width, 16, "\(style)/\(label) collapsed horizontally: \(size)")
                XCTAssertGreaterThan(size.height, 10, "\(style)/\(label) collapsed vertically: \(size)")
                XCTAssertLessThanOrEqual(size.height, TokenroomTokens.menuRowHeight + 4, "\(style)/\(label) overflowed menu bar height: \(size)")
                if style == .highest, !meters.isEmpty {
                    XCTAssertLessThan(size.width, 120, ".highest must stay one figure wide even with \(meters.count) providers")
                }
            }
        }
    }

    func testPopoverViewRendersCleanlyAcrossAllStylesAndProviderCounts() throws {
        let all = Provider.allCases
        let now = Date()
        let counts = [0, 1, 19]

        for style in PopoverStyle.allCases {
            for count in counts {
                let enabled = Array(all.prefix(count))
                let folder = try makeFolder()
                let cache = SnapshotCache(directory: folder)
                var seeded: [Provider: QuotaSnapshot] = [:]
                for (index, provider) in enabled.enumerated() {
                    let window = QuotaWindow(
                        id: "weekly",
                        kind: .weekly,
                        title: "Weekly",
                        usedPercent: Double((index * 19) % 101),
                        resetsAt: now.addingTimeInterval(Double(index + 1) * 3600),
                        windowSeconds: 7 * 86_400
                    )
                    seeded[provider] = try QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: now, planLabel: "Pro")
                }
                if !seeded.isEmpty { cache.save(seeded) }

                let defaults = makeDefaults(enabled: enabled, style: style)
                let store = QuotaStore(
                    settings: AppSettings(defaults: defaults),
                    clients: [],
                    cache: cache
                )
                defer { store.stop() }

                let view = PopoverView(store: store, onSettings: { _ in })
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: style.width, height: 640)
                host.layoutSubtreeIfNeeded()
                let size = host.fittingSize
                XCTAssertTrue(size.width.isFinite && size.height.isFinite, "\(style)/\(count) produced non-finite size \(size)")
                XCTAssertGreaterThanOrEqual(size.width, style.width - 2, "\(style)/\(count) collapsed below style width")
                XCTAssertLessThanOrEqual(size.width, style.width + 2, "\(style)/\(count) overflowed style width")
                XCTAssertGreaterThan(size.height, 40, "\(style)/\(count) collapsed vertically")
                XCTAssertLessThanOrEqual(size.height, 900, "\(style)/\(count) overflowed bounded popover height: \(size.height)")
            }
        }
    }
}
