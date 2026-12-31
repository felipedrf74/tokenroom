import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Tokenroom

@MainActor
final class PopoverInteractionTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []
    private var windows: [NSWindow] = []
    private let day: TimeInterval = 86_400

    override func setUp() async throws { buildAccessibilityTree(true) }

    override func tearDown() async throws {
        buildAccessibilityTree(false)
        windows.forEach { $0.close() }
        suites.forEach(TestDefaults.remove)
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        windows = []
        suites = []
        folders = []
    }

    private func makeStore(clients: [any ProviderClient] = [], enabled: [Provider], style: PopoverStyle = .orbit) throws -> QuotaStore {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        defaults.set(enabled.map(\.rawValue), forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue), forKey: "knownProviders")
        defaults.set(style.rawValue, forKey: "popoverStyle")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return QuotaStore(settings: AppSettings(defaults: defaults), clients: clients, cache: SnapshotCache(directory: folder))
    }

    private func reading(_ provider: Provider, _ used: Double, resetsIn: TimeInterval = 3 * 86_400, at now: Date) throws -> QuotaSnapshot {
        try QuotaSnapshot.headlined(by: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used,
                                                     resetsAt: now.addingTimeInterval(resetsIn), windowSeconds: 7 * day)], provider: provider, fetchedAt: now)
    }

    private func buildAccessibilityTree(_ isOn: Bool) {
        let set = Selector(("accessibilitySetValue:forAttribute:"))
        if NSApp.responds(to: set) { _ = NSApp.perform(set, with: NSNumber(value: isOn), with: "AXEnhancedUserInterface") }
    }

    private func show(_ view: some View, width: CGFloat, height: CGFloat? = nil) -> NSWindow {
        for _ in 0..<5 {
            let window = open(view, width: width, height: height)
            if !spoken(window).isEmpty { return window }
            window.close()
        }
        return open(view, width: width, height: height)
    }

    private func open(_ view: some View, width: CGFloat, height: CGFloat?) -> NSWindow {
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: width, height: height ?? hosting.view.fittingSize.height))
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderFrontRegardless()
        windows.append(window)
        settle()
        return window
    }

    private func settle(_ seconds: TimeInterval = 0.25) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private struct Spoken: Equatable {
        var text: String
        var frame: NSRect
    }

    private func spoken(_ window: NSWindow) -> [Spoken] {
        func walk(_ element: NSObject, _ depth: Int) -> [Spoken] {
            guard depth < 40 else { return [] }
            func read(_ name: String) -> Any? { element.responds(to: Selector(name)) ? element.value(forKey: name) : nil }
            let label = ["accessibilityLabel", "accessibilityValue"].compactMap { name in
                (read(name) as? NSAttributedString)?.string ?? read(name) as? String
            }.filter { !$0.isEmpty }.joined(separator: ", ")
            let own = label.isEmpty ? [] : [Spoken(text: label, frame: (read("accessibilityFrame") as? NSValue)?.rectValue ?? .zero)]
            return own + (read("accessibilityChildren") as? [NSObject] ?? []).flatMap { walk($0, depth + 1) }
        }
        return window.contentView.map { walk($0, 0) } ?? []
    }

    private func key(_ character: String, _ modifiers: NSEvent.ModifierFlags = .command, in window: NSWindow) throws -> NSEvent {
        let codes = ["1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
                     "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "[": kVK_ANSI_LeftBracket,
                     "q": kVK_ANSI_Q, "w": kVK_ANSI_W]
        let code = try XCTUnwrap(codes[character.lowercased()])
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                                              isARepeat: false, keyCode: UInt16(code)))
    }

    private func row(_ provider: Provider, in items: [Spoken]) -> Spoken? {
        items.first { $0.text.hasPrefix("\(provider.displayName), ") || $0.text == provider.displayName }
    }

    private func order(_ providers: [Provider], in window: NSWindow) -> [Provider] {
        let items = spoken(window)
        let rows = providers.compactMap { provider in row(provider, in: items).map { (provider, $0.frame) } }
        return rows.sorted { lhs, rhs in
            if lhs.1.maxY == rhs.1.maxY { return lhs.1.minX < rhs.1.minX }
            return lhs.1.maxY > rhs.1.maxY
        }.map(\.0)
    }

    private func press(_ label: String, isPrefix: Bool = false, in window: NSWindow) throws {
        func find(_ element: NSObject, _ depth: Int) -> NSObject? {
            guard depth < 40 else { return nil }
            func read(_ name: String) -> Any? { element.responds(to: Selector(name)) ? element.value(forKey: name) : nil }
            let text = (read("accessibilityLabel") as? NSAttributedString)?.string ?? read("accessibilityLabel") as? String
            if isPrefix ? text?.hasPrefix(label) == true : text == label, element.responds(to: Selector(("accessibilityPerformPress"))) { return element }
            return (read("accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap { find($0, depth + 1) }.first
        }
        let button = try XCTUnwrap(window.contentView.flatMap { find($0, 0) }, "No button named \(label)")
        _ = button.perform(Selector(("accessibilityPerformPress")))
        settle()
    }

    private func fillWithSevenUrgentPlans(_ store: QuotaStore, at now: Date) throws -> (urgent: [Provider], ready: [Provider]) {
        let urgent: [Provider] = Array(Provider.allCases.prefix(7))
        let ready = Array(Provider.allCases.dropFirst(7))
        for (index, provider) in urgent.enumerated() {
            store.statuses[provider] = .live(try reading(provider, 99 - Double(index), at: now))
        }
        for (index, provider) in ready.enumerated() {
            store.statuses[provider] = .live(try reading(provider, 5 + Double(index), at: now))
        }
        for provider in Provider.allCases { store.checkedAt[provider] = now }
        store.ageReadings(at: now)
        return (urgent, ready)
    }

    func testSettingsShowsSignInFailureOnlyOnTheMatchingRowWithRecovery() throws {
        let store = try makeStore(enabled: [.grok, .grokBot])
        defer { store.stop() }
        store.statuses[.grokBot] = .signedOut("Sign in")
        store.statuses[.grok] = .expired("Session expired", cached: nil)
        store.signIn.phase = .failed(.grokBot, GrokBotCredentials.accessHint)
        let window = show(SettingsView(store: store, request: SettingsTabRequest(), search: "Grok"), width: 820, height: 620)
        let denied = spoken(window)
        XCTAssertTrue(row(.grokBot, in: denied)?.text.contains(GrokBotCredentials.accessHint) == true)
        XCTAssertEqual(denied.filter { $0.text.contains(GrokBotCredentials.accessHint) }.count, 1)
        XCTAssertTrue(denied.contains { $0.text == "Sign In, Grok Bot" })

        let timeout = "Couldn't finish Grok Build sign-in."
        store.signIn.phase = .failed(.grok, timeout)
        settle()
        let timedOut = spoken(window)
        XCTAssertTrue(row(.grok, in: timedOut)?.text.contains(timeout) == true)
        XCTAssertFalse(timedOut.contains { $0.text.contains(GrokBotCredentials.accessHint) })
        XCTAssertTrue(timedOut.contains { $0.text == "Sign In, Grok Build" })

        store.signIn.phase = .running(.grok)
        settle()
        XCTAssertFalse(spoken(window).contains { $0.text.contains(timeout) })
        XCTAssertTrue(spoken(window).contains { $0.text == "Cancel" })
    }

    func testAPlanReadyToUseIsInViewWithSevenUrgentPlansInEveryStyle() throws {
        let now = Date.now
        for style in PopoverStyle.allCases {
            let store = try makeStore(enabled: Provider.allCases, style: style)
            defer { store.stop() }
            let plans = try fillWithSevenUrgentPlans(store, at: now)
            let window = show(PopoverView(store: store, onSettings: { _ in }), width: style.width)
            let items = spoken(window)
            let footer = try XCTUnwrap(items.first { $0.text == "Settings" }).frame
            let heading = try XCTUnwrap(items.first { $0.text == "Ready to use" }, "\(style)").frame
            XCTAssertGreaterThan(heading.minY, footer.maxY, "\(style): the heading is below the fold")
            let best = try XCTUnwrap(row(plans.ready[0], in: items), "\(style)").frame
            XCTAssertGreaterThan(best.minY, footer.maxY + 18, "\(style): the plan with the most room is below the fold")
            if style == .orbit {
                let expected = Array(plans.urgent.prefix(3)) + plans.ready + Array(plans.urgent.dropFirst(3))
                XCTAssertEqual(order(Provider.allCases, in: window), expected)
                for provider in expected {
                    XCTAssertEqual(items.filter { $0.text.hasPrefix("\(provider.displayName), ") }.count, 1, "\(provider)")
                }
                let first = try XCTUnwrap(row(plans.urgent[0], in: items)).frame
                let third = try XCTUnwrap(row(plans.urgent[2], in: items)).frame
                XCTAssertEqual(first.maxY, third.maxY, accuracy: 1)
                XCTAssertLessThan(first.maxX, third.minX)
            } else {
                XCTAssertEqual(order(plans.urgent, in: window).count, 3, "\(style)")
            }
            XCTAssertLessThanOrEqual(window.contentView?.frame.height ?? 0, 700, "\(style)")
            try press(style == .orbit ? "Move 4 up" : "Show 4 more", in: window)
            XCTAssertEqual(Set(order(plans.urgent, in: window)), Set(plans.urgent), "\(style)")
        }
    }

    func testOrbitAnnouncesTheSameRecentForecastAsTheCard() throws {
        let now = Date.now
        let end = now.addingTimeInterval(3600)
        let session = QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 50,
                                  resetsAt: end, windowSeconds: 5 * 3600)
        let snapshot = try QuotaSnapshot.headlined(by: [session], provider: .openai, fetchedAt: now)
        let forecast = Pace(verdict: .plentyLeft, delta: -30, elapsedFraction: 0.8, resetsAt: end,
                            runsOutAt: now.addingTimeInterval(3000), severity: .critical)
        let card = ProviderCard(provider: .openai, status: .live(snapshot), checkedAt: now,
                                windowPaces: ["session": forecast], date: now)
        let grid = OrbitGrid(cards: [card], numbers: [:], isDense: false, showRemaining: false,
                             showResets: false, preview: .constant(nil), open: { _ in })
        let window = show(grid, width: PopoverStyle.orbit.width)
        let expected = Pace.shortMoment(try XCTUnwrap(forecast.currentRunOut), now: now, timeZone: .current)
        let labels = spoken(window).map(\.text)
        XCTAssertTrue(labels.contains { $0.contains("Runs out " + expected) }, labels.joined(separator: ", "))
    }

    func testUrgentPlansAreAllShownWhenNothingElseIsReady() throws {
        let now = Date.now
        let store = try makeStore(enabled: Array(Provider.allCases.prefix(5)))
        defer { store.stop() }
        for provider in Provider.allCases.prefix(5) { store.statuses[provider] = .live(try reading(provider, 90, at: now)) }
        store.ageReadings(at: now)
        let window = show(PopoverView(store: store, onSettings: { _ in }), width: 420)
        XCTAssertEqual(order(Array(Provider.allCases.prefix(5)), in: window).count, 5)
        XCTAssertFalse(spoken(window).contains { $0.text.hasPrefix("Show ") })
    }

    func testShortcutsAndDetailAreOnlyForPlansThatWereRead() throws {
        let now = Date.now
        let store = try makeStore(enabled: [.openai, .cursor, .grok])
        defer { store.stop() }
        store.statuses[.openai] = .live(try reading(.openai, 40, at: now))
        store.statuses[.cursor] = .loading
        store.statuses[.grok] = .rateLimited(until: now.addingTimeInterval(600), cached: nil)
        store.ageReadings(at: now)
        let window = show(PopoverView(store: store, onSettings: { _ in }), width: 420)
        for number in ["2", "3"] {
            XCTAssertFalse(window.performKeyEquivalent(with: try key(number, in: window)), "Nothing to open with Command \(number)")
            settle(0.1)
            XCTAssertFalse(window.performKeyEquivalent(with: try key("[", in: window)), "No detail opened")
        }
        XCTAssertTrue(window.performKeyEquivalent(with: try key("1", in: window)))
        settle(0.1)
        XCTAssertTrue(window.performKeyEquivalent(with: try key("[", in: window)), "The plan that was read opens")

        let detail = show(PopoverView(store: store, onSettings: { _ in }, expanded: [.cursor]), width: 420)
        XCTAssertFalse(spoken(detail).contains { $0.text == "Back to all providers" })
    }

    func testRowsAndShortcutsStayStillWhileThePopoverIsOpen() async throws {
        let now = Date.now
        for style in PopoverStyle.allCases {
            let store = try makeStore(enabled: [.openai, .claude, .grok, .cursor], style: style)
            defer { store.stop() }
            store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
            store.statuses[.claude] = .live(try reading(.claude, 30, at: now))
            store.statuses[.cursor] = .live(try reading(.cursor, 95, at: now))
            store.statuses[.openai] = .loading
            store.ageReadings(at: now)
            let popover = PopoverOrder()
            popover.opened(store)
            let window = show(PopoverView(store: store, order: popover, onSettings: { _ in }), width: style.width)
            let before = order([.openai, .claude, .grok, .cursor], in: window)
            XCTAssertEqual(before, [.cursor, .grok, .claude, .openai], "\(style)")

            store.statuses[.openai] = .live(try reading(.openai, 97, at: now))
            store.statuses[.grok] = .live(try reading(.grok, 100, at: now))
            store.statuses[.cursor] = .live(try reading(.cursor, 1, at: now))
            settle()
            XCTAssertEqual(order([.openai, .claude, .grok, .cursor], in: window), before, "\(style)")
            XCTAssertEqual(popover.groups(store).shown, before, "\(style)")
            let used = style == .classic ? spoken(window).map(\.text).joined(separator: ", ")
                : try XCTUnwrap(row(.grok, in: spoken(window)), "\(style)").text
            XCTAssertTrue(used.contains("100%"), "\(style): \(used)")
            XCTAssertTrue(used.contains(" 0% left"), "\(style): \(used)")
            if style != .classic { XCTAssertTrue(used.contains("Limit reached"), "\(style): \(used)") }
            XCTAssertFalse(spoken(window).contains { $0.text == "No reading yet" }, "\(style): the plan in it has been read")

            popover.opened(store)
            settle()
            XCTAssertEqual(order([.openai, .claude, .grok, .cursor], in: window), [.grok, .openai, .cursor, .claude], "\(style)")
        }
    }

    func testPressingARowWithVoiceOverOpensThatPlanInEveryStyle() throws {
        let now = Date.now
        for style in PopoverStyle.allCases where style != .classic {
            let store = try makeStore(enabled: [.openai, .grok], style: style)
            defer { store.stop() }
            store.statuses[.openai] = .live(try reading(.openai, 40, at: now))
            store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
            store.ageReadings(at: now)
            let window = show(PopoverView(store: store, onSettings: { _ in }), width: style.width)
            try press("OpenAI, ", isPrefix: true, in: window)
            XCTAssertTrue(spoken(window).contains { $0.text == "Back to all providers" }, "\(style)")
        }
    }

    func testAnExplicitRefreshRanksAgainWhenItEnds() async throws {
        let now = Date.now
        let gate = AsyncTestGate()
        defer { gate.open() }
        let store = try makeStore(clients: [ReadingClient(provider: .openai, gate: gate, snapshot: try reading(.openai, 97, at: now))], enabled: [.openai, .grok])
        defer { store.stop() }
        store.statuses[.openai] = .live(try reading(.openai, 40, at: now))
        store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
        store.ageReadings(at: now)
        let popover = PopoverOrder()
        popover.opened(store)
        let refresh = Task { await popover.refresh(store) }
        await gate.waitUntilEntered()
        XCTAssertEqual(popover.groups(store).shown, [.grok, .openai])
        gate.open()
        await refresh.value
        XCTAssertEqual(popover.groups(store).attention, [.openai])
        XCTAssertEqual(popover.groups(store).ready, [.grok])
    }

    func testTurningAPlanOnOrOffRanksAgainAndASignInJoinsAtTheEnd() throws {
        let now = Date.now
        let store = try makeStore(enabled: [.openai, .grok, .claude, .devin])
        defer { store.stop() }
        store.statuses[.openai] = .live(try reading(.openai, 40, at: now))
        store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
        store.statuses[.claude] = .live(try reading(.claude, 60, at: now))
        store.statuses[.devin] = .signedOut("Sign in")
        store.ageReadings(at: now)
        let popover = PopoverOrder()
        popover.opened(store)
        XCTAssertEqual(popover.groups(store).disconnected, [.devin])
        store.statuses[.openai] = .signedOut("Sign in")
        store.statuses[.devin] = .live(try reading(.devin, 96, at: now))
        XCTAssertEqual(popover.groups(store).shown, [.grok, .openai, .claude, .devin])
        XCTAssertEqual(popover.groups(store).disconnected, [])

        store.settings.setEnabled(.claude, false)
        XCTAssertEqual(popover.groups(store).attention, [.devin])
        XCTAssertEqual(popover.groups(store).ready, [.grok])
        XCTAssertEqual(popover.groups(store).disconnected, [.openai])
    }

    private func waitForPage(in window: NSWindow, matching matches: ([String]) -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        settle()
        repeat {
            if matches(spoken(window).map(\.text)) { return true }
            settle(0.02)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private func checkShortcuts(_ expected: [Provider], phase: String, in window: NSWindow) throws {
        XCTAssertEqual(order(expected, in: window), expected, "[shortcut \(phase) order]")
        for (index, provider) in expected.enumerated() {
            let number = String(index + 1)
            let stage = "[shortcut \(phase) \(number)"
            guard window.performKeyEquivalent(with: try key(number, in: window)) else {
                XCTFail("\(stage) number] Command-\(number) was not handled")
                continue
            }
            let isOpen = waitForPage(in: window) { texts in
                texts.contains("Back to all providers") && texts.contains(provider.displayName)
            }
            XCTAssertTrue(isOpen, "\(stage) detail] Expected \(provider.displayName)")
            guard window.performKeyEquivalent(with: try key("[", in: window)) else {
                XCTFail("\(stage) back] Command-[ was not handled")
                continue
            }
            let returned = waitForPage(in: window) { texts in
                !texts.contains("Back to all providers") && texts.contains("Ready to use")
            }
            XCTAssertTrue(returned, "\(stage) list] Expected the plan list after \(provider.displayName)")
        }
    }

    func testShortcutsCountTheRowsOnScreenWhetherTheGroupIsFoldedOrNot() throws {
        let now = Date.now
        let urgent: [Provider] = [.claude, .openai, .cursor, .grok, .copilot]
        let ready: [Provider] = [.devin, .zai]
        let store = try makeStore(enabled: urgent + ready)
        defer { store.stop() }
        for (index, provider) in urgent.enumerated() { store.statuses[provider] = .live(try reading(provider, 98 - Double(index), at: now)) }
        for (index, provider) in ready.enumerated() { store.statuses[provider] = .live(try reading(provider, 10 + Double(index), at: now)) }
        store.ageReadings(at: now)
        let popover = PopoverOrder()
        popover.opened(store)
        let window = show(PopoverView(store: store, order: popover, onSettings: { _ in }), width: PopoverStyle.orbit.width)
        let initial = Array(urgent.prefix(3)) + ready + Array(urgent.dropFirst(3))
        try checkShortcuts(initial, phase: "folded", in: window)
        try press("Move 2 up", in: window)
        try checkShortcuts(urgent + ready, phase: "unfolded", in: window)
    }

    func testAFoldedPlanThatIsUsedUpIsNamedOnTheButtonAndNothingMoves() throws {
        let now = Date.now
        let urgent: [Provider] = [.claude, .openai, .cursor, .grok, .copilot]
        for style in PopoverStyle.allCases {
            let store = try makeStore(enabled: urgent + [.devin], style: style)
            defer { store.stop() }
            for (index, provider) in urgent.enumerated() { store.statuses[provider] = .live(try reading(provider, 96 - Double(index), at: now)) }
            store.statuses[.devin] = .live(try reading(.devin, 10, at: now))
            store.ageReadings(at: now)
            let popover = PopoverOrder()
            popover.opened(store)
            let window = show(PopoverView(store: store, order: popover, onSettings: { _ in }), width: style.width)
            let before = order(urgent + [.devin], in: window)
            let leading: [Provider] = [.claude, .openai, .cursor, .devin]
            XCTAssertEqual(before, style == .orbit ? leading + [.grok, .copilot] : leading, "\(style)")
            XCTAssertTrue(spoken(window).contains { $0.text == (style == .orbit ? "Move 2 up" : "Show 2 more") }, "\(style)")

            store.statuses[.grok] = .live(try reading(.grok, 100, at: now))
            settle()
            XCTAssertEqual(order(urgent + [.devin], in: window), before, "\(style)")
            try press(style == .orbit ? "Move 2 up, 1 used up" : "Show 2 more, 1 used up", in: window)
            XCTAssertEqual(order(urgent + [.devin], in: window), urgent + [.devin], "\(style)")
            XCTAssertTrue(spoken(window).contains { $0.text == (style == .orbit ? "Keep ready plans near the top" : "Show fewer") }, "\(style)")
        }
    }

    func testAPopoverOpenedBeforeAnyReadingRanksOnceWhenTheFirstRoundEnds() throws {
        let now = Date.now
        let plans: [Provider] = [.claude, .openai, .cursor, .grok]
        let store = try makeStore(enabled: plans)
        defer { store.stop() }
        for provider in plans { store.statuses[provider] = .loading }
        store.ageReadings(at: now)
        let popover = PopoverOrder()
        popover.opened(store)
        let window = show(PopoverView(store: store, order: popover, onSettings: { _ in }), width: PopoverStyle.orbit.width)
        let before = order(plans, in: window)
        XCTAssertEqual(before.count, 4)

        store.isRefreshing = true
        store.statuses[.claude] = .live(try reading(.claude, 30, at: now))
        store.statuses[.openai] = .live(try reading(.openai, 100, at: now))
        store.statuses[.cursor] = .live(try reading(.cursor, 10, at: now))
        settle()
        XCTAssertEqual(order(plans, in: window), before, "The round is still going")

        store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
        store.isRefreshing = false
        settle()
        XCTAssertEqual(order(plans, in: window), [.openai, .cursor, .grok, .claude])
        XCTAssertTrue(spoken(window).contains { $0.text == "Needs attention" })

        store.isRefreshing = true
        store.statuses[.claude] = .live(try reading(.claude, 100, at: now))
        store.isRefreshing = false
        settle()
        XCTAssertEqual(order(plans, in: window), [.openai, .cursor, .grok, .claude], "Only the first round ranks")
    }

    func testAnExpiredBalanceKeepsItsAmountOnScreenAndInVoiceOver() throws {
        let now = Date.now
        let balance = QuotaWindow(id: "balance", kind: .pool, title: "Balance", usedPercent: 0, resetsAt: nil,
                                  amount: QuotaAmount(remaining: 12.4, unit: "usd"), metered: false)
        let snapshot = try QuotaSnapshot.headlined(by: [balance], provider: .openrouter, fetchedAt: now)
        for style in PopoverStyle.allCases where style != .classic {
            let store = try makeStore(enabled: [.openrouter, .grok], style: style)
            defer { store.stop() }
            store.statuses[.openrouter] = .expired("Key rejected.", cached: snapshot)
            store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
            store.ageReadings(at: now)
            let window = show(PopoverView(store: store, onSettings: { _ in }), width: style.width)
            let label = try XCTUnwrap(row(.openrouter, in: spoken(window)), "\(style)").text
            XCTAssertTrue(label.contains("\(AmountFormat.text(12.4, unit: "usd")) left"), "\(style): \(label)")
            XCTAssertTrue(label.contains("Key rejected"), "\(style): \(label)")
        }
    }

    func testMacAndIPhoneGroupASharedXPlanByItsWeekAndTheRowStillNamesExtraUsage() throws {
        let now = Date.now
        let week = QuotaWindow(id: "primary", kind: .weekly, title: "Weekly", usedPercent: 20, resetsAt: now.addingTimeInterval(3 * day), windowSeconds: 7 * day)
        let extra = QuotaWindow(id: "on-demand", kind: .pool, title: "Extra usage", usedPercent: 95, resetsAt: now.addingTimeInterval(3 * day), windowSeconds: 7 * day)
        let snapshot = try QuotaSnapshot.headlined(by: [week, extra], provider: .grok, fetchedAt: now)
        var relay = RelayProvider(provider: .grok, status: .live(snapshot), checkedAt: now)
        let alone = UsageBoard([(provider: relay, history: [:], source: "Mac", origin: .mac)], showsAllClose: true, now: now)
        XCTAssertEqual(alone.groups.attention, ["grok"], "Outside a shared plan every limit counts")
        relay.sharedXConnections = ["cursor", "grokBot"]
        let mac = PopoverGroups.make([.init(provider: .grok, reading: relay, isShared: true)], now: now)
        let iPhone = UsageBoard([(provider: relay, history: [:], source: "Mac", origin: .mac)], showsAllClose: true, now: now)
        XCTAssertEqual(mac.ready, [.grok])
        XCTAssertEqual(mac.attention, [])
        XCTAssertEqual(iPhone.groups.ready, ["grok"])
        XCTAssertEqual(iPhone.groups.attention, [])
        let summary = iPhone.plans[0].summary
        XCTAssertEqual(summary.lead?.id, "primary", "The figure is the week's, as on the Mac")
        XCTAssertEqual(summary.others.filter(\.isClose).map(\.id), ["on-demand"], "Extra usage keeps its warning")

        for style in PopoverStyle.allCases {
            let store = try makeStore(enabled: [.grok, .grokBot, .cursor, .claude], style: style)
            defer { store.stop() }
            store.settings.sharedXSource = .grok
            store.statuses[.grok] = .live(snapshot)
            store.statuses[.claude] = .live(try reading(.claude, 40, at: now))
            store.ageReadings(at: now)
            let window = show(PopoverView(store: store, onSettings: { _ in }), width: style.width)
            let texts = spoken(window).map(\.text)
            XCTAssertFalse(texts.contains("Needs attention"), "\(style): \(texts)")
            XCTAssertTrue(texts.contains { $0.contains("Extra usage") } && texts.contains { $0.contains("5% left") }, "\(style): \(texts)")
        }
    }

    func testCreditsWithNoLimitAreUsedAndMoneyIsSpent() throws {
        let snapshot = try CopilotBilling.snapshot(used: 120, plan: CopilotBilling.plan(named: "Free"), now: .now)
        let window = try XCTUnwrap(snapshot.windows.first.map(RelayWindow.init))
        XCTAssertEqual(ReadingText.headline(window, now: .now), "120 credits used")
        XCTAssertEqual(window.amount.flatMap(ReadingText.amountDetail), "120 credits used")
        for unit in ["usd", "cny"] {
            let money = QuotaAmount(used: 12, unit: unit)
            XCTAssertEqual(ReadingText.amountHeadline(money)?.hasSuffix(" spent"), true)
            XCTAssertEqual(ReadingText.amountDetail(money)?.hasSuffix(" spent"), true)
        }
    }

    func testCommandWClosesThePopoverAndNotTheWindowBehindIt() throws {
        let behind = show(Text("Settings"), width: 300, height: 200)
        behind.styleMask = [.titled, .closable]
        var closed = 0
        let closeKey = PopoverCloseKey { closed += 1 }
        closeKey.start()
        defer { closeKey.stop() }
        NSApp.postEvent(try key("q", .option, in: behind), atStart: false)
        NSApp.postEvent(try key("w", in: behind), atStart: false)
        var passed: [String] = []
        while let event = NSApp.nextEvent(matching: .keyDown, until: Date().addingTimeInterval(0.3), inMode: .default, dequeue: true) {
            passed.append(event.charactersIgnoringModifiers ?? "")
            NSApp.sendEvent(event)
        }
        XCTAssertEqual(closed, 1, "Seen by the window: \(passed)")
        XCTAssertTrue(behind.isVisible)
        XCTAssertTrue(PopoverCloseKey.matches(try key("w", in: behind)))
        XCTAssertTrue(PopoverCloseKey.matches(try key("W", [.command, .capsLock], in: behind)))
        XCTAssertFalse(PopoverCloseKey.matches(try key("w", [.command, .shift], in: behind)))
        XCTAssertFalse(PopoverCloseKey.matches(try key("q", in: behind)))
        XCTAssertFalse(PopoverCloseKey.matches(try key("w", [], in: behind)))
    }

    func testTheDetailGivesTheMonthsEstimateOnce() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = Date.now
        let start = calendar.startOfDay(for: now).addingTimeInterval(-9 * day)
        let days = DailySpend(start: start, totals: Array(repeating: 10, count: 10))
        let spend = QuotaWindow(id: "spend-month", kind: .monthly, title: "This month", usedPercent: 0, resetsAt: start.addingTimeInterval(30 * day), startsAt: start,
                                amount: QuotaAmount(used: 100, unit: "usd"), metered: false, days: days)
        let snapshot = try QuotaSnapshot.headlined(by: [spend], provider: .openaiOrg, fetchedAt: now)
        let estimate = AmountFormat.projected(300, unit: "usd")
        for style in PopoverStyle.allCases {
            let store = try makeStore(enabled: [.openaiOrg], style: style)
            defer { store.stop() }
            store.statuses[.openaiOrg] = .live(snapshot)
            store.checkedAt[.openaiOrg] = now
            store.ageReadings(at: now)
            let window = show(PopoverView(store: store, onSettings: { _ in }, expanded: [.openaiOrg]), width: style.width)
            let texts = spoken(window).map(\.text)
            XCTAssertEqual(texts.filter { $0.contains(estimate) }.count, 1, "\(style): \(texts)")
            XCTAssertTrue(texts.contains { $0.contains("based on the last 7 full days") }, "\(style): \(texts)")
        }
    }

    func testTheDetailSaysThatALimitResetOnlyOnce() throws {
        let now = Date.now
        let store = try makeStore(enabled: [.openai, .grok])
        defer { store.stop() }
        store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
        store.statuses[.openai] = .live(try QuotaSnapshot.headlined(by: [
            QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 40, resetsAt: now.addingTimeInterval(3 * day), windowSeconds: 7 * day),
            QuotaWindow(id: "session", kind: .session, title: "Session", usedPercent: 40, resetsAt: now.addingTimeInterval(-60), windowSeconds: 5 * 3600),
        ], provider: .openai, fetchedAt: now.addingTimeInterval(-600)))
        store.ageReadings(at: now)
        for style in PopoverStyle.allCases where style != .classic {
            store.settings.popoverStyle = style
            let window = show(PopoverView(store: store, onSettings: { _ in }, expanded: [.openai]), width: 420)
            let texts = spoken(window).map(\.text).filter { $0.localizedCaseInsensitiveContains("awaiting reading") }
            XCTAssertEqual(texts.count, 1, "\(style): \(texts)")
        }
    }

    func testAnExpiredPlanKeepsItsUsedFigureAndNamesItselfFirst() throws {
        let now = Date.now
        for style in PopoverStyle.allCases where style != .classic {
            let store = try makeStore(enabled: [.openai, .grok, .cursor], style: style)
            defer { store.stop() }
            store.statuses[.openai] = .expired("Session expired. Run codex login to reconnect.", cached: try reading(.openai, 78, at: now))
            store.statuses[.grok] = .live(try reading(.grok, 20, at: now))
            store.statuses[.cursor] = .loading
            store.ageReadings(at: now)
            let window = show(PopoverView(store: store, onSettings: { _ in }), width: 420)
            let texts = spoken(window).map(\.text)
            let start = try XCTUnwrap(texts.firstIndex(of: "Needs attention")), end = try XCTUnwrap(texts.firstIndex(of: "Ready to use"))
            let row = Array(texts[(start + 1)..<end])
            XCTAssertTrue(row.first?.hasPrefix("OpenAI, ") == true, "\(style): \(row)")
            XCTAssertTrue(row.first?.contains("78% used") == true, "\(style): \(row)")
            XCTAssertTrue(row.first?.contains("Session expired") == true, "\(style): \(row)")
            XCTAssertEqual(row.dropFirst().count, 1, "\(style): only Sign In follows, got \(row)")
            let unread = Array(texts[(try XCTUnwrap(texts.firstIndex(of: "No reading yet")) + 1)...])
            XCTAssertTrue(unread.first?.hasPrefix("Cursor") == true, "\(style): \(unread)")
        }
    }
}

private struct ReadingClient: ProviderClient {
    let provider: Provider
    let gate: AsyncTestGate
    let snapshot: QuotaSnapshot

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        await gate.wait()
        return .success(snapshot)
    }
}
