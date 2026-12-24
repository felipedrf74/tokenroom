import Dispatch
import XCTest
@testable import Tokenroom

final class TimeLimitTests: XCTestCase {
    func testTheDeadlineFiresWhileEveryDispatchWorkerIsBlocked() async throws {
        let release = DispatchSemaphore(value: 0)
        let blocked = 200
        for _ in 0..<blocked { DispatchQueue.global(qos: .userInitiated).async { Self.wait(for: release) } }
        let clock = ContinuousClock()
        let started = clock.now
        let answer = await TimeLimit.run(0.5, otherwise: -1) {
            Self.wait(for: release)
            return 1
        }
        let elapsed = clock.now - started
        for _ in 0...blocked { release.signal() }
        XCTAssertEqual(answer, -1)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(480))
        XCTAssertLessThan(elapsed, .seconds(4))
    }

    private static func wait(for release: DispatchSemaphore) { release.wait() }

    func testAnAnswerInTimeEndsTheWaitAndTheDeadlineChangesNothing() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        for step in 0..<200 {
            let answer = await TimeLimit.run(0.05, otherwise: -1) { step }
            XCTAssertTrue(answer == step || answer == -1)
        }
        let quick = await TimeLimit.run(30, otherwise: -1) { 7 }
        XCTAssertEqual(quick, 7)
        XCTAssertLessThan(clock.now - started, .seconds(15))
        try await Task.sleep(for: .milliseconds(100))
    }

    func testCancellingTheCallerReturnsAtOnce() async {
        let clock = ContinuousClock()
        let started = clock.now
        let caller = Task { await TimeLimit.run(30, otherwise: -1) { try? await Task.sleep(for: .seconds(30)); return 1 } }
        caller.cancel()
        let answer = await caller.value
        XCTAssertEqual(answer, -1)
        XCTAssertLessThan(clock.now - started, .seconds(5))
    }

    func testAPauseLastsAsLongAsAskedAndEndsAtOnceWhenCancelled() async throws {
        let clock = ContinuousClock()
        var started = clock.now
        try await TimeLimit.pause(0.1)
        XCTAssertGreaterThanOrEqual(clock.now - started, .milliseconds(95))

        started = clock.now
        let pauses = (0..<100).map { _ in Task { try await TimeLimit.pause(30) } }
        await Task.yield()
        pauses.forEach { $0.cancel() }
        for pause in pauses {
            do {
                try await pause.value
                XCTFail("A cancelled pause must not look finished")
            } catch { XCTAssertTrue(error is CancellationError) }
        }
        XCTAssertLessThan(clock.now - started, .seconds(10))
    }
}
