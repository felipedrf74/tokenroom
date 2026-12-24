import XCTest
@testable import Tokenroom

final class SyncProblemTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    private func health(_ entries: [(SyncHealth.Channel, SyncHealth.Code, TimeInterval)]) -> SyncHealth {
        entries.reduce(into: SyncHealth()) { $0.record($1.0, $1.1, at: now.addingTimeInterval($1.2)) }
    }

    func testAFailedReadOrSendIsAProblemUntilTheNextOneWorks() {
        XCTAssertNil(SyncHealth().problem(sends: true))
        XCTAssertNil(health([(.cloudRead, .ok, 0), (.cloudWrite, .trimmed, 0), (.backgroundRefresh, .ok, 0)]).problem(sends: true))
        XCTAssertEqual(health([(.cloudRead, .timedOut, 0)]).problem(sends: true), .cloudRead)
        XCTAssertNil(health([(.cloudRead, .failed, -60), (.cloudRead, .ok, 0)]).problem(sends: true))
        XCTAssertEqual(health([(.cloudRead, .ok, 0), (.cloudWrite, .tooLarge, 0)]).problem(sends: true), .cloudWrite)
        XCTAssertNil(health([(.cloudWrite, .failed, 0)]).problem(sends: false), "This iPhone has nothing to send any more")
    }

    func testAFailedBackgroundRefreshIsForgottenOnceARealReadWorks() {
        XCTAssertEqual(health([(.cloudRead, .ok, -60), (.backgroundRefresh, .failed, 0)]).problem(sends: true), .backgroundRefresh)
        XCTAssertNil(health([(.backgroundRefresh, .failed, -60), (.cloudRead, .ok, 0)]).problem(sends: true))
    }

    func testAMissingWatchIsNotASyncProblem() {
        XCTAssertNil(health([(.handoffSend, .notPaired, 0), (.phoneReply, .failed, 0)]).problem(sends: true))
    }

    func testAKeyHintNamesThePageAndTheDevice() {
        for provider in [Provider.openrouter, .deepseek] {
            XCTAssertTrue(provider.expiredHint.hasSuffix("Add a new one in Settings › API Keys in Tokenroom on your Mac."), provider.expiredHint)
        }
    }
}
