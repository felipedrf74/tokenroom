import XCTest
@testable import Tokenroom

final class StatusItemClickTests: XCTestCase {
    func testOnlyARightOrControlClickOpensTheMenu() {
        XCTAssertTrue(StatusItemController.opensMenu(type: .rightMouseUp, modifiers: []))
        XCTAssertTrue(StatusItemController.opensMenu(type: .leftMouseUp, modifiers: .control))
        XCTAssertFalse(StatusItemController.opensMenu(type: .leftMouseUp, modifiers: []))
        XCTAssertFalse(StatusItemController.opensMenu(type: nil, modifiers: []), "VoiceOver presses the item without a mouse event")
    }
}
