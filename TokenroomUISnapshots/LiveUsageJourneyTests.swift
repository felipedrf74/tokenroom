import XCTest

final class LiveUsageJourneyTests: XCTestCase {
    private var app: XCUIApplication!
    private var launchedAt = Date()
    private var output: URL?
    private var log: [[String: String]] = []
    private var metrics: [String: Double] = [:]

    override func setUpWithError() throws {
        continueAfterFailure = false
        if let path = ProcessInfo.processInfo.environment["TOKENROOM_EVIDENCE_DIR"], !path.isEmpty {
            output = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: output!, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        app?.terminate()
        guard let output else { return }
        let base = name.filter(\.isLetter)
        if !log.isEmpty {
            let data = try JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output.appendingPathComponent("\(base)-states.json"))
        }
        if !metrics.isEmpty {
            let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output.appendingPathComponent("\(base)-metrics.json"))
        }
    }

    private func launch(_ scenario: String) {
        app = XCUIApplication()
        app.launchArguments = ["-TokenroomUsageScenario", scenario, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        launchedAt = Date()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    private var elapsed: Double { Date().timeIntervalSince(launchedAt) }

    private func tile(_ provider: String) -> XCUIElement {
        app.descendants(matching: .any)["tokenroom.tile.\(provider)"]
    }

    private func header(startingWith prefix: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func waitFor(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return condition()
    }

    private func record(_ step: String, providers: [String] = ["claude", "openai"]) {
        var entry = ["step": step, "elapsed": String(format: "%.1f", elapsed)]
        for provider in providers where tile(provider).exists {
            entry[provider] = (tile(provider).value as? String) ?? ""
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

    func testOpeningTheAppBringsNewNumbersFromTheMacWithinSeconds() {
        launch("live")
        XCTAssertTrue(waitFor(10) { tile("claude").exists }, "Saved readings show at once")
        metrics["firstValueShown"] = elapsed
        XCTAssertTrue(tile("claude").label.contains("42"), "The Mac's last reading, 7 minutes old")
        record("01-opened")

        XCTAssertTrue(waitFor(30) { header(startingWith: "Live from Mac").exists }, "The Mac answers the iPhone's request")
        metrics["macAnswered"] = elapsed
        record("02-live")

        XCTAssertTrue(waitFor(30) { tile("openai").label.contains("31") }, "The quick provider's new number arrives first")
        metrics["firstNewNumber"] = elapsed
        XCTAssertTrue(tile("claude").label.contains("42"), "while the slower one still shows its last reading")
        record("03-first-new-number")

        XCTAssertTrue(waitFor(30) { tile("claude").label.contains("49") }, "The slower provider follows")
        metrics["allNewNumbers"] = elapsed
        XCTAssertTrue((tile("claude").value as? String)?.hasPrefix("Current") == true)
        record("04-all-new")
        XCTAssertLessThan(metrics["allNewNumbers"] ?? .infinity, 30, "Every number is new within half a minute of opening")
    }

    func testAMacWithoutLiveAnswersIsNamedAndNothingIsInvented() {
        launch("old-mac")
        XCTAssertTrue(waitFor(10) { tile("claude").exists })
        let note = app.descendants(matching: .any)["tokenroom.live.note"]
        XCTAssertTrue(waitFor(15) { note.exists }, "An older Mac can't answer, and the screen says what to do")
        XCTAssertTrue(note.label.contains("Update Tokenroom on your Mac"))
        metrics["toldToUpdate"] = elapsed
        Thread.sleep(forTimeInterval: 10)
        XCTAssertTrue(tile("claude").label.contains("42"), "The last reading stays as it was, with its age")
        XCTAssertFalse(header(startingWith: "Live").exists)
        record("01-old-mac")
    }

    func testAMacThatDoesNotAnswerIsCalledOutWithinAMinute() {
        launch("asleep")
        XCTAssertTrue(waitFor(10) { tile("claude").exists })
        XCTAssertTrue(waitFor(10) { header(startingWith: "From Mac · asking").exists }, "The iPhone says it asked")
        record("01-asking")
        XCTAssertTrue(waitFor(60) { header(startingWith: "Your Mac isn't answering").exists }, "and says so when nothing comes back")
        metrics["calledOut"] = elapsed
        let note = app.descendants(matching: .any)["tokenroom.live.note"]
        XCTAssertTrue(note.exists && note.label.contains("asleep"))
        record("02-not-answering")
        XCTAssertLessThan(metrics["calledOut"] ?? .infinity, 60)
    }
}
