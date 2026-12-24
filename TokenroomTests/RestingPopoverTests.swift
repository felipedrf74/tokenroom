import AppKit
import SwiftUI
import XCTest
@testable import Tokenroom

@MainActor
final class RestingPopoverTests: XCTestCase {
    @Observable
    final class Readings {
        var value = 0
        var rows = 2
        @ObservationIgnored var evaluations = 0
        @ObservationIgnored var shown = ""
        @ObservationIgnored var select: () -> Void = {}
    }

    private struct Content: View {
        let readings: Readings
        @State private var selected = 0

        var body: some View {
            let _ = record()
            VStack(spacing: 0) {
                Text("\(readings.value)").frame(height: 20)
                ForEach(0..<readings.rows, id: \.self) { _ in Color.clear.frame(height: 50) }
            }
            .frame(width: 300)
        }

        private func record() {
            readings.evaluations += 1
            readings.shown = "\(readings.value)/\(selected)"
            readings.select = { selected += 1 }
        }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func makePopover(_ readings: Readings) -> (RestingPopover, NSWindow) {
        let content = NSHostingController(rootView: Content(readings: readings))
        content.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 40, height: 22), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 22))
        window.orderFrontRegardless()
        return (RestingPopover(content), window)
    }

    func testAClosedPopoverDoesNoWorkAndOpensWithItsStateAndTheLatestReading() async throws {
        let readings = Readings()
        let (popover, window) = makePopover(readings)
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        popover.show(relativeTo: view)
        XCTAssertEqual(popover.contentSize.height, 120)
        readings.select()
        await waitUntil { readings.shown == "0/1" }
        popover.close()
        await waitUntil { popover.window == nil }
        XCTAssertNil(popover.window)

        let before = readings.evaluations
        for _ in 0..<10 {
            readings.value += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        readings.rows = 4
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(readings.evaluations, before, "Nobody sees it, so nothing is drawn")

        popover.show(relativeTo: view)
        XCTAssertEqual(readings.shown, "10/1", "The first frame has the newest reading and the provider that was open")
        XCTAssertEqual(popover.contentSize.height, 220, "At its new size")
        popover.close()
        await waitUntil { popover.window == nil }
    }

    func testOpeningAgainWhileItClosesKeepsItOpen() async throws {
        let readings = Readings()
        let (popover, window) = makePopover(readings)
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        popover.show(relativeTo: view)
        await waitUntil { popover.isShown }
        try await Task.sleep(for: .milliseconds(400))
        popover.close()
        popover.show(relativeTo: view)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertTrue(popover.isShown)
        XCTAssertNotNil(popover.window)
        readings.value = 7
        await waitUntil { readings.shown == "7/0" }
        XCTAssertEqual(readings.shown, "7/0")
        popover.close()
        await waitUntil { popover.window == nil }
        XCTAssertNil(popover.window)
    }

    func testAPopoverClosedFromOutsideRestsAndCanOpenAgain() async throws {
        let readings = Readings()
        let (popover, window) = makePopover(readings)
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        let anchor = NSView(frame: view.bounds)
        view.addSubview(anchor)
        var closes = 0
        popover.onClose = { closes += 1 }
        popover.show(relativeTo: anchor)
        try await Task.sleep(for: .milliseconds(400))
        anchor.removeFromSuperview()
        await waitUntil { closes == 1 && popover.window == nil }
        XCTAssertEqual(closes, 1)
        XCTAssertNil(popover.window)
        let before = readings.evaluations
        for _ in 0..<5 {
            readings.value += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(readings.evaluations, before)
        popover.show(relativeTo: view)
        XCTAssertTrue(popover.isShown)
        XCTAssertEqual(readings.shown, "5/0")
        popover.close()
        await waitUntil { popover.window == nil }
    }

    func testReopeningWhileItClosesNeverReportsAClose() async throws {
        let (popover, window) = makePopover(Readings())
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        var closes = 0
        popover.onClose = { closes += 1 }
        popover.show(relativeTo: view)
        await waitUntil { popover.isShown }
        try await Task.sleep(for: .milliseconds(400))
        popover.close()
        popover.show(relativeTo: view)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertTrue(popover.isShown)
        XCTAssertEqual(closes, 0, "The click monitors of an open popover stay")

        popover.close()
        await waitUntil { popover.window == nil }
        XCTAssertNil(popover.window)
        XCTAssertEqual(closes, 1, "The real close is still reported, once")
    }
}
