import XCTest

final class UsageFreshnessJourneyTests: XCTestCase {
    private var app: XCUIApplication!
    private var launchedAt = Date()
    private var output: URL?
    private var log: [[String: String]] = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        if let path = ProcessInfo.processInfo.environment["TOKENROOM_EVIDENCE_DIR"], !path.isEmpty {
            output = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: output!, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        app?.terminate()
        guard let output, !log.isEmpty else { return }
        let data = try JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("\(name.filter(\.isLetter))-states.json"))
    }

    private func launch(_ scenario: String) {
        app = XCUIApplication()
        app.launchArguments = ["-TokenroomUsageScenario", scenario, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        launchedAt = Date()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    private func tile(_ provider: String) -> XCUIElement {
        app.descendants(matching: .any)["tokenroom.tile.\(provider)"]
    }

    private func value(_ provider: String) -> String {
        (tile(provider).value as? String) ?? ""
    }

    private func waitUntil(elapsed seconds: TimeInterval) {
        let remaining = seconds - Date().timeIntervalSince(launchedAt)
        if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
    }

    private func expect(_ provider: String, startsWith prefix: String, within timeout: TimeInterval, _ message: String) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if value(provider).hasPrefix(prefix) { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("\(message): \(provider) is \"\(value(provider))\"")
    }

    private func record(_ step: String, providers: [String]) {
        var entry = ["step": step, "elapsed": String(format: "%.1f", Date().timeIntervalSince(launchedAt))]
        for provider in providers where tile(provider).exists {
            entry[provider] = value(provider)
            entry["\(provider).label"] = tile(provider).label
        }
        log.append(entry)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = step
        attachment.lifetime = .keepAlways
        add(attachment)
        if let output {
            try? shot.pngRepresentation.write(to: output.appendingPathComponent("\(name.filter(\.isLetter))-\(step).png"))
        }
    }

    func testStaleReadingIsShownThenRecoversInTheSameLaunch() {
        launch("recovery")
        let providers = ["claude", "openai", "grok"]
        XCTAssertTrue(tile("claude").waitForExistence(timeout: 10))
        XCTAssertTrue(tile("openai").exists)
        expect("claude", startsWith: "Aging", within: 5, "A 59-minute-old reading says it is aging")
        expect("grok", startsWith: "Aging", within: 5, "A 20-minute-old reading says it is aging")
        expect("openai", startsWith: "Current", within: 5, "A 2-minute-old reading is current")
        XCTAssertTrue(app.staticTexts["From Mac · checked 59m ago"].exists, "The header dates from the oldest live reading")
        record("01-aging", providers: providers)

        waitUntil(elapsed: 22)
        expect("claude", startsWith: "Stale", within: 3, "Past an hour the reading turns stale on its own, without a minute tick")
        XCTAssertTrue(value("openai").hasPrefix("Current"), "Another provider stays current beside it")
        XCTAssertTrue(tile("claude").label.localizedCaseInsensitiveContains("last known"), "The stale tile says its numbers are old")
        record("02-stale", providers: providers)

        waitUntil(elapsed: 32)
        let resetDeadline = Date().addingTimeInterval(3)
        while !tile("openai").label.contains("Reset · awaiting reading"), Date() < resetDeadline { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertTrue(tile("openai").label.contains("Reset · awaiting reading"), "A window past its reset stops showing its old percentage")
        record("03-reset", providers: providers)

        expect("claude", startsWith: "Current", within: 60, "A newer reading in iCloud reaches the screen by the next refresh")
        XCTAssertTrue(tile("claude").label.contains("48"), "The new value is shown, not the old one")
        record("04-recovered", providers: providers)
    }

    func testSilentMacIsNamedAsTheCause() {
        launch("silent-mac")
        XCTAssertTrue(tile("claude").waitForExistence(timeout: 10))
        expect("claude", startsWith: "Stale", within: 5, "A 3-hour-old reading is stale")
        XCTAssertTrue(tile("claude").label.contains("Your Mac created this update 3h ago."), "Identify when the Mac prepared the reading")
        XCTAssertTrue(app.staticTexts["From Mac · 2 stale"].exists, "No live reading lends the header a recent time")
        record("01-silent-mac", providers: ["claude", "openai"])
    }

    func testICloudOutageRecoversOnItsOwn() {
        launch("offline")
        XCTAssertFalse(tile("claude").waitForExistence(timeout: 8), "Nothing is invented while iCloud can't be read")
        XCTAssertTrue(app.staticTexts["Couldn't reach iCloud. Trying again soon."].exists, "The outage is said as it is")
        record("01-offline", providers: ["claude"])
        XCTAssertTrue(tile("claude").waitForExistence(timeout: 90), "The next retry brings readings in without a relaunch")
        expect("claude", startsWith: "Current", within: 5, "The readings that arrive are current")
        record("02-recovered", providers: ["claude", "openai"])
    }
}
