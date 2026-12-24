import XCTest

final class WatchUISnapshotTests: XCTestCase {
    private var output: URL!

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let path = ProcessInfo.processInfo.environment["TOKENROOM_SNAPSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("Set TOKENROOM_SNAPSHOT_DIR to capture screenshots.")
        }
        output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = ["-AppleLocale", "en_US", "-AppleLanguages", "(en)"] + arguments
        app.launch()
        Thread.sleep(forTimeInterval: 2)
        return app
    }

    private func shoot(_ name: String) {
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: output.appendingPathComponent("\(name).png"))
    }

    func testScreens() {
        let list = launch(["-sampleMode", "YES"])
        shoot("watch-list")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.45)
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-list-scrolled")
        list.swipeUp()
        list.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-list-end")
        for (id, name) in [("claude", "claude"), ("openai", "openai"), ("deepseek", "balance")] {
            let app = launch(["-sampleMode", "YES", "-TokenroomOpen", "tokenroom://provider/\(id)"])
            shoot("watch-detail-\(name)")
            XCUIDevice.shared.rotateDigitalCrown(delta: 0.45)
            Thread.sleep(forTimeInterval: 1)
            shoot("watch-detail-\(name)-scrolled")
            app.swipeUp()
        }
        _ = launch(["-TokenroomEmpty", "YES"])
        shoot("watch-empty")
        _ = launch(["-TokenroomGallery", "YES"])
        shoot("watch-complications")
        let tinted = launch(["-TokenroomComplicationsTinted", "YES"])
        shoot("watch-complications-tinted")
        tinted.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-complications-tinted-scrolled")
        let edge = launch(["-TokenroomComplicationsEdge", "YES"])
        shoot("watch-complications-edge")
        edge.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-complications-edge-scrolled")
        let stack = launch(["-TokenroomSmartStack", "YES"])
        shoot("watch-smart-stack")
        stack.swipeUp()
        stack.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-smart-stack-end")
        let statesList = launch(["-TokenroomWatchScenario", "states"])
        shoot("watch-states-list")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5)
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-states-list-mid")
        statesList.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-states-list-scrolled")
        for (id, name) in [("openai", "stale"), ("copilot", "expired"), ("claude", "paired")] {
            let detail = launch(["-TokenroomWatchScenario", "states", "-TokenroomOpen", "tokenroom://provider/\(id)"])
            shoot("watch-states-detail-\(name)")
            detail.swipeUp()
        }
        _ = launch(["-sampleMode", "YES", "-TokenroomWatchCompact", "YES"])
        shoot("watch-compact-40mm")
        let edgeList = launch(["-TokenroomWatchScenario", "edge"])
        shoot("watch-edge-list")
        edgeList.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shoot("watch-edge-list-scrolled")
        for (id, name) in [("claude", "third-limit"), ("deepseek", "stale-balance")] {
            _ = launch(["-TokenroomWatchScenario", "edge", "-TokenroomOpen", "tokenroom://provider/\(id)"])
            shoot("watch-edge-detail-\(name)")
        }
    }
}
