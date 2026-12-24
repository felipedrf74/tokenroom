import AppKit
import SwiftUI
import XCTest
@testable import Tokenroom

@MainActor
final class SettingsSearchTests: XCTestCase {
    private func find<Wanted: NSView>(_ type: Wanted.Type, in view: NSView) -> Wanted? {
        (view as? Wanted) ?? view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }

    func testTypingNeverLeavesAPageThatAlreadyMatches() throws {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: 0)
        defer { TestDefaults.remove(name) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [], cache: SnapshotCache(directory: folder))
        defer { store.stop() }
        let request = SettingsTabRequest()
        request.tab = .alerts
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store, request: request)))
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 820, height: 620))
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderFrontRegardless()
        defer { window.close() }
        func settle(_ seconds: TimeInterval = 0.2) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        settle(0.3)
        let content = try XCTUnwrap(window.contentView)
        let field = try XCTUnwrap(find(NSSearchField.self, in: content.superview ?? content))
        window.makeFirstResponder(field)
        settle(0.1)
        func type(_ text: String) {
            field.currentEditor()?.selectAll(nil)
            field.currentEditor()?.insertText(text)
            settle()
        }
        type("balance")
        XCTAssertEqual(request.tab, .alerts)
        type("quiet")
        XCTAssertEqual(request.tab, .alerts)
        type("status line")
        XCTAssertEqual(request.tab, .providers, "Alerts doesn't match, so the first page that does opens")
        type("budget")
        XCTAssertEqual(request.tab, .keys)
        type("DeepSeek")
        XCTAssertEqual(request.tab, .keys)
        field.currentEditor()?.deleteBackward(nil)
        settle()
        XCTAssertEqual(request.tab, .keys)
    }

    func testTheStatusLineBridgeOpensOnlyForItsOwnWords() {
        for query in ["status line", "Status-line", "bridge", " statusline "] {
            XCTAssertTrue(SettingsSearch.findsBridge(query), query)
            XCTAssertTrue(SettingsPage.page(for: .providers).matches(query.trimmingCharacters(in: .whitespaces)), query)
        }
        for query in ["", "s", "Claude", "settings.json"] {
            XCTAssertFalse(SettingsSearch.findsBridge(query), query)
        }
    }

    func testNewsChoicesInSettingsNarrowToTheSearchAndNeverGoEmpty() {
        let labs = [(id: "openai", name: "OpenAI"), (id: "mistralai", name: "Mistral")]
        let all = SettingsSearch.news(labs, query: "")
        XCTAssertEqual(all.labs.map(\.id), ["openai", "mistralai"])
        XCTAssertFalse(all.tools.isEmpty)
        let mistral = SettingsSearch.news(labs, query: "mistral")
        XCTAssertEqual(mistral.labs.map(\.id), ["mistralai"])
        XCTAssertLessThan(mistral.tools.count, all.tools.count)
        let nothing = SettingsSearch.news(labs, query: "changelog-nobody-has")
        XCTAssertEqual(nothing.labs.map(\.id), all.labs.map(\.id))
        XCTAssertEqual(nothing.tools.map(\.id), all.tools.map(\.id))
        XCTAssertTrue(SettingsPage.page(for: .news).matches("Mistral"))
    }

    func testTheSharedXSubscriptionIsFound() {
        for query in [XSubscription.name, "shared x"] {
            XCTAssertTrue(SettingsPage.page(for: .providers).matches(query), query)
            XCTAssertEqual(SettingsSearch.providers(Provider.allCases, query: query), Provider.allCases.filter(XSubscription.connections.contains), query)
        }
    }

    @MainActor
    func testNewsOpensOnThePageThatWasAskedFor() {
        let request = NewsPageRequest()
        XCTAssertEqual(request.page, .destination(.today))
        request.open(.destination(.following))
        XCTAssertEqual(request.page, .destination(.following))
        XCTAssertEqual(request.count, 1)
        request.open(NewsPage(.today))
        XCTAssertEqual(request.page, .destination(.today))
        XCTAssertEqual(NewsPage(.models), .filter(.models))
    }
}
