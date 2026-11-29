import XCTest

final class RealRelayTimingTests: XCTestCase {
    func testRecordWhatTheRealRelayShows() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let seconds = environment["TOKENROOM_REAL_RELAY_SECONDS"].flatMap(Double.init), seconds > 0 else {
            throw XCTSkip("Runs only when TOKENROOM_REAL_RELAY_SECONDS is set: it reads the signed-in iCloud account")
        }
        let output = environment["TOKENROOM_EVIDENCE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let providers = (environment["TOKENROOM_REAL_RELAY_PROVIDERS"] ?? "openai").split(separator: ",").map(String.init)

        let app = XCUIApplication()
        app.launchArguments = ["-onboarded", "YES", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        let launched = Date()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))

        var log: [[String: Any]] = [["event": "launch", "at": launched.timeIntervalSince1970]]
        var last: [String: String] = [:]
        var shots = 0
        let end = launched.addingTimeInterval(seconds)
        while Date() < end {
            var state: [String: String] = [:]
            let header = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Live from' OR label BEGINSWITH 'From ' OR label BEGINSWITH 'Your Mac'")).firstMatch
            state["header"] = header.exists ? header.label : ""
            for provider in providers {
                let tile = app.descendants(matching: .any)["tokenroom.tile.\(provider)"]
                guard tile.exists else { continue }
                state["\(provider).value"] = (tile.value as? String) ?? ""
                state["\(provider).label"] = tile.label
            }
            let note = app.descendants(matching: .any)["tokenroom.live.note"]
            state["note"] = note.exists ? note.label : ""
            if state != last {
                var entry: [String: Any] = ["event": "change", "at": Date().timeIntervalSince1970]
                for (key, value) in state where value != last[key] { entry[key] = value }
                log.append(entry)
                last = state
                if let output, shots < 40 {
                    shots += 1
                    try? XCUIScreen.main.screenshot().pngRepresentation
                        .write(to: output.appendingPathComponent(String(format: "real-%02d.png", shots)))
                }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if let output {
            let data = try JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output.appendingPathComponent("real-relay-timeline.json"))
        }
    }
}
