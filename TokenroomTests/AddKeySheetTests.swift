import AppKit
import SwiftUI
import XCTest
@testable import Tokenroom

@MainActor
final class AddKeySheetTests: XCTestCase {
    func testEscapeDuringTestingDiscardsTheLateResult() throws {
        try pressEscape(during: .testing)
    }

    func testEscapeDuringSavingWaitsForSuccess() throws {
        try pressEscape(during: .successfulSave)
    }

    func testEscapeBecomesAvailableAgainAfterAFailedSave() throws {
        try pressEscape(during: .failedSave)
    }

    private enum Scenario { case testing, successfulSave, failedSave }

    private func pressEscape(during scenario: Scenario) throws {
        let started = expectation(description: "Reached \(scenario)")
        let finish = DispatchSemaphore(value: 0)
        defer { finish.signal() }
        @Sendable func pause() {
            started.fulfill()
            XCTAssertEqual(finish.wait(timeout: .now() + 10), .success)
        }

        StubURLProtocol.reset()
        StubURLProtocol.handler = { _ in
            if scenario == .testing { pause() }
            return (200, Data(#"{"data":{"limit":null,"usage":10}}"#.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }

        let keychain = FakeKeychain()
        keychain.failure = { operation, _ in
            guard operation == .add else { return nil }
            if scenario == .testing { XCTFail("Cancelled validation reached persistence") }
            else { pause() }
            return scenario == .failedSave ? errSecInteractionNotAllowed : nil
        }
        let keys = APIKeyStore(keychain: keychain.operations, usesDataProtection: false)
        var presented = true
        var saves = 0
        let host = Color.clear.frame(width: 640, height: 480).sheet(isPresented: Binding(get: { presented }, set: { presented = $0 })) {
            AddKeySheet(provider: .openrouter, keys: keys) { saves += 1 }
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: host))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderFrontRegardless()
        defer { window.close() }
        func settle(_ seconds: TimeInterval = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        settle(0.35)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        func input(_ view: NSView) -> NSSecureTextField? {
            (view as? NSSecureTextField) ?? view.subviews.lazy.compactMap(input).first
        }
        let field = try XCTUnwrap(input(content))
        sheet.makeFirstResponder(field)
        try XCTUnwrap(field.currentEditor()).insertText("placeholder")
        settle()
        func press(_ character: String, code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: sheet.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: code))
            if !sheet.performKeyEquivalent(with: event) { sheet.sendEvent(event) }
        }
        try press("\r", code: 36)
        wait(for: [started], timeout: 3)
        settle()
        try press("\u{1b}", code: 53)
        settle()
        XCTAssertEqual(presented, scenario != .testing, "Only validation can be cancelled")
        XCTAssertEqual(saves, 0)
        finish.signal()
        settle(0.35)
        XCTAssertEqual(saves, scenario == .successfulSave ? 1 : 0)
        XCTAssertEqual(keychain.count, saves)
        if scenario == .failedSave {
            XCTAssertTrue(presented)
            XCTAssertTrue(field.isEnabled)
            try press("\u{1b}", code: 53)
            settle()
        }
        XCTAssertFalse(presented)
    }
}
