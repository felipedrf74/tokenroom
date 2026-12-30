import UIKit
import XCTest

final class UISnapshotTests: XCTestCase {
    private var output: URL!
    private var fixture = ""

    override func setUpWithError() throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["TOKENROOM_SNAPSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("Set TOKENROOM_SNAPSHOT_DIR to capture screenshots.")
        }
        output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        fixture = environment["TOKENROOM_SNAPSHOT_FIXTURE"] ?? ""
        requestedLook = environment["TOKENROOM_SNAPSHOT_LOOK"].flatMap(Look.init(rawValue:))
    }

    private enum Look: String, CaseIterable {
        case light, dark
        var suffix: String { self == .dark ? "-dark" : "" }
        var appearance: XCUIDevice.Appearance { self == .dark ? .dark : .light }
        var marker: String { "tokenroom.appearance.\(rawValue)" }
    }

    private var requestedLook: Look?
    private var currentLook: Look = .light
    private var looks: [Look] { requestedLook.map { [$0] } ?? Look.allCases }

    private func launch(_ arguments: [String], look: Look = .light, sample: Bool = true) -> XCUIApplication {
        if requestedLook == nil {
            XCUIDevice.shared.appearance = look.appearance
        }
        currentLook = look
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = ["-TokenroomSnapshotNews", fixture, "-TokenroomSnapshotConnect", "YES", "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
            + (sample ? ["-sampleMode", "YES"] : []) + arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Tokenroom did not come to the foreground")
        Thread.sleep(forTimeInterval: 1.6)
        current = app
        return app
    }

    private var current: XCUIApplication?

    private func shoot(_ name: String) {
        guard let app = current, app.state == .runningForeground else {
            XCTFail("Tokenroom was not in the foreground for \(name); nothing saved")
            return
        }
        if let requestedLook, requestedLook != currentLook { return }
        let other: Look = currentLook == .dark ? .light : .dark
        guard app.descendants(matching: .any)[currentLook.marker].waitForExistence(timeout: 3),
              !app.descendants(matching: .any)[other.marker].exists else {
            XCTFail("Tokenroom isn't in its \(currentLook.rawValue) appearance for \(name); nothing saved")
            return
        }
        let data = app.screenshot().pngRepresentation
        do {
            try data.write(to: output.appendingPathComponent("\(name).png"))
        } catch {
            XCTFail("Couldn't save \(name): \(error)")
        }
    }

    private func tab(_ app: XCUIApplication, _ title: String) {
        let button = app.tabBars.buttons[title].firstMatch
        if button.waitForExistence(timeout: 3) { button.tap() } else { app.buttons[title].firstMatch.tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    private func tap(_ app: XCUIApplication, _ title: String) {
        let exact = app.buttons[title].firstMatch
        let button = exact.waitForExistence(timeout: 3) ? exact : app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        guard button.waitForExistence(timeout: 3) else {
            XCTFail("No button \(title)")
            return
        }
        button.tap()
        Thread.sleep(forTimeInterval: 1)
    }

    func testUsage() {
        for look in looks {
            let app = launch(["-onboarded", "YES"], look: look)
            shoot("iphone-usage\(look.suffix)")
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-usage-scrolled\(look.suffix)")
        }
    }

    func testUsageStates() {
        for look in looks {
            for state in ["one", "four", "every", "tight", "calm", "stale", "expired", "offline", "names", "mixed"] {
                let app = launch(["-TokenroomUsageScenario", state], look: look, sample: false)
                Thread.sleep(forTimeInterval: 1.5)
                shoot("iphone-usage-\(state)\(look.suffix)")
                if ["every", "tight", "expired"].contains(state) {
                    let more = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show '")).firstMatch
                    if more.exists { more.tap() }
                    let lost = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Not connected'")).firstMatch
                    if lost.exists { lost.tap() }
                    Thread.sleep(forTimeInterval: 0.8)
                    shoot("iphone-usage-\(state)-open\(look.suffix)")
                }
            }
            for (name, size) in [("large-text", "UICTContentSizeCategoryAccessibilityL"), ("largest-text", "UICTContentSizeCategoryAccessibilityXXXL"), ("small-text", "UICTContentSizeCategoryXS")] {
                let app = launch(["-onboarded", "YES", "-UIPreferredContentSizeCategoryName", size], look: look)
                shoot("iphone-usage-\(name)\(look.suffix)")
                app.swipeUp()
                Thread.sleep(forTimeInterval: 0.8)
                shoot("iphone-usage-\(name)-scrolled\(look.suffix)")
            }
        }
    }

    func testProviderDetails() {
        for (id, name) in [("claude", "claude"), ("openai", "openai"), ("deepseek", "balance"), ("anthropicOrg", "org")] {
            for look in looks {
                let app = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://provider/\(id)"], look: look)
                shoot("iphone-detail-\(name)\(look.suffix)")
                if name == "claude" {
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 0.8)
                    shoot("iphone-detail-\(name)-scrolled\(look.suffix)")
                }
            }
        }
    }

    func testProviderDetailStates() {
        for look in looks {
            let large = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://provider/claude", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"], look: look)
            shoot("iphone-detail-large-text\(look.suffix)")
            large.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-detail-large-text-scrolled\(look.suffix)")
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://provider/claude", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], look: look)
            shoot("iphone-detail-largest-text\(look.suffix)")
            let stale = launch(["-TokenroomUsageScenario", "stale"], look: look, sample: false)
            Thread.sleep(forTimeInterval: 1.5)
            let tile = stale.descendants(matching: .any)["tokenroom.tile.claude"].firstMatch
            guard tile.waitForExistence(timeout: 5) else {
                XCTFail("No tile for the stale plan")
                continue
            }
            tile.tap()
            let summary = stale.descendants(matching: .any)["tokenroom.summary.claude"].firstMatch
            guard summary.waitForExistence(timeout: 5) else {
                XCTFail("No inline summary for the stale plan")
                continue
            }
            summary.tap()
            Thread.sleep(forTimeInterval: 1.2)
            shoot("iphone-detail-stale\(look.suffix)")
        }
    }

    func testUsageBreakdown() {
        for look in looks {
            for (name, size) in [("", "UICTContentSizeCategoryL"), ("-large-text", "UICTContentSizeCategoryAccessibilityL")] {
                let app = launch(["-onboarded", "YES", "-TokenroomGallery", "breakdown", "-UIPreferredContentSizeCategoryName", size], look: look)
                for page in 1...(name.isEmpty ? 2 : 4) {
                    shoot("iphone-breakdown\(name)-\(page)\(look.suffix)")
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 0.8)
                }
            }
            for id in ["anthropicOrg", "copilot", "openrouter"] {
                let app = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://provider/\(id)"], look: look)
                app.swipeUp()
                Thread.sleep(forTimeInterval: 0.8)
                shoot("iphone-breakdown-in-\(id)\(look.suffix)")
            }
        }
    }

    func testNews() {
        for look in looks {
            let app = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
            shoot("iphone-news-today\(look.suffix)")
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-news-today-scrolled\(look.suffix)")
            app.swipeDown()
            for destination in ["Following", "Skills", "Saved"] {
                tap(app, destination)
                shoot("iphone-news-\(destination.lowercased())\(look.suffix)")
                if destination == "Skills" {
                    app.swipeUp()
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 0.8)
                    shoot("iphone-news-skills-end\(look.suffix)")
                }
            }
            tap(app, "Today")
            for (index, name) in ["releases", "models"].enumerated() {
                let links = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] 'See All'"))
                if links.count > index {
                    links.element(boundBy: index).tap()
                    Thread.sleep(forTimeInterval: 1)
                    shoot("iphone-news-collection-\(name)\(look.suffix)")
                    app.navigationBars.buttons.element(boundBy: 0).tap()
                    Thread.sleep(forTimeInterval: 0.8)
                }
                app.swipeUp()
                Thread.sleep(forTimeInterval: 0.6)
            }
        }
    }

    func testNewsExceptions() {
        let folder = URL(fileURLWithPath: fixture).deletingLastPathComponent()
        let normal = fixture
        defer { fixture = normal }
        func openCollection(_ app: XCUIApplication) -> Bool {
            let links = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] 'See All'"))
            guard links.count > 0 else { return false }
            links.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 1)
            return true
        }
        for look in looks {
            for state in ["quiet", "pending", "unreachable"] {
                fixture = folder.appendingPathComponent("\(state)/news.json").path
                _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
                shoot("iphone-news-\(state)\(look.suffix)")
            }
            fixture = folder.appendingPathComponent("failed/news.json").path
            let app = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
            if openCollection(app) {
                shoot("iphone-news-collection-failed\(look.suffix)")
                let search = app.searchFields.firstMatch
                if search.waitForExistence(timeout: 3) {
                    search.tap()
                    search.typeText("zzz")
                    app.swipeDown()
                    Thread.sleep(forTimeInterval: 1)
                    shoot("iphone-news-collection-empty\(look.suffix)")
                }
            }
        }
        fixture = normal
        for (name, path) in [("", normal), ("-failed", folder.appendingPathComponent("failed/news.json").path)] {
            fixture = path
            for look in looks {
                let app = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"], look: look)
                if name.isEmpty { shoot("iphone-news-large-text\(look.suffix)") }
                for _ in 0..<6 {
                    if openCollection(app) {
                        shoot("iphone-news-collection-large-text\(name)\(look.suffix)")
                        break
                    }
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    func testNewsStates() {
        let folder = URL(fileURLWithPath: fixture).deletingLastPathComponent()
        let normal = fixture
        defer { fixture = normal }

        for look in looks {
            fixture = normal
            let app = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
            if app.buttons["Read article"].firstMatch.waitForExistence(timeout: 3) {
                app.buttons["Read article"].firstMatch.tap()
                Thread.sleep(forTimeInterval: 1)
                shoot("iphone-news-story-detail\(look.suffix)")
                app.navigationBars.buttons.element(boundBy: 0).tap()
                Thread.sleep(forTimeInterval: 0.8)
            }
            tap(app, "Skills")
            let firstSkill = app.buttons.matching(NSPredicate(format: "label CONTAINS 'PR review'")).firstMatch
            if firstSkill.waitForExistence(timeout: 3) {
                firstSkill.tap()
                Thread.sleep(forTimeInterval: 1)
                shoot("iphone-news-skill-detail\(look.suffix)")
                app.navigationBars.buttons.element(boundBy: 0).tap()
                Thread.sleep(forTimeInterval: 0.8)
            }

            fixture = folder.appendingPathComponent("long-titles/news.json").path
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
            shoot("iphone-news-active-status\(look.suffix)")

            fixture = folder.appendingPathComponent("one-story/news.json").path
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
            shoot("iphone-news-one-story\(look.suffix)")

            fixture = folder.appendingPathComponent("quiet/news.json").path
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news", "-TokenroomSnapshotFollowNone", "YES"], look: look)
            shoot("iphone-news-nothing-followed\(look.suffix)")

            fixture = folder.appendingPathComponent("offline-saved/news.json").path
            let offlineApp = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
            tap(offlineApp, "Saved")
            shoot("iphone-news-offline-saved\(look.suffix)")

            fixture = folder.appendingPathComponent("skills-failed/news.json").path
            let failedSkillsApp = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news"], look: look)
            tap(failedSkillsApp, "Skills")
            shoot("iphone-news-skills-error\(look.suffix)")

            fixture = normal
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://news", "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue], look: look)
            shoot("iphone-news-xxxl\(look.suffix)")
        }
    }

    func testSettings() {
        for look in looks {
            let app = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://settings"], look: look)
            shoot("iphone-settings\(look.suffix)")
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-settings-scrolled\(look.suffix)")
            app.swipeDown()
            tap(app, "Sync and devices")
            shoot("iphone-settings-sync\(look.suffix)")
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-settings-sync-scrolled\(look.suffix)")
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://alerts"], look: look)
            shoot("iphone-settings-alerts\(look.suffix)")
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://keys"], look: look)
            shoot("iphone-settings-keys\(look.suffix)")
            _ = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://connect"], look: look)
            shoot("iphone-settings-plans\(look.suffix)")
        }
    }

    func testFirstRun() {
        for look in looks {
            _ = launch(["-onboarded", "NO"], look: look, sample: false)
            shoot("iphone-onboarding\(look.suffix)")
            _ = launch(["-onboarded", "YES"], look: look, sample: false)
            shoot("iphone-empty\(look.suffix)")
            let first = launch(["-TokenroomUsageScenario", "first-run"], look: look, sample: false)
            shoot("iphone-onboarding-signin\(look.suffix)")
            let mac = first.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Connect your Mac'")).firstMatch
            if mac.waitForExistence(timeout: 3) {
                mac.tap()
                Thread.sleep(forTimeInterval: 1)
                shoot("iphone-onboarding-mac\(look.suffix)")
            }
            let empty = launch(["-TokenroomUsageScenario", "no-plans"], look: look, sample: false)
            shoot("iphone-empty-signin\(look.suffix)")
            tap(empty, "Sign in to a plan")
            shoot("iphone-plans-signin\(look.suffix)")
        }
    }

    func testWidgets() {
        for look in looks {
            let app = launch(["-onboarded", "YES", "-TokenroomGallery", "home"], look: look)
            shoot("iphone-widgets-home\(look.suffix)")
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-widgets-home-scrolled\(look.suffix)")
        }
        if looks.contains(.dark) {
            for page in ["list", "tiles", "compact", "few", "states"] {
                let app = launch(["-onboarded", "YES", "-TokenroomGallery", page], look: .dark)
                shoot("iphone-widgets-\(page)-dark")
                app.swipeUp()
                Thread.sleep(forTimeInterval: 0.8)
                shoot("iphone-widgets-\(page)-scrolled-dark")
                if page == "states" {
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 0.8)
                    shoot("iphone-widgets-\(page)-end-dark")
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 0.8)
                    shoot("iphone-widgets-\(page)-last-dark")
                }
            }
        }
        if looks.contains(.light) {
            for page in ["compact", "states"] {
                _ = launch(["-onboarded", "YES", "-TokenroomGallery", page], look: .light)
                shoot("iphone-widgets-\(page)")
            }
        }
        if looks.contains(.dark) {
            let settings = launch(["-onboarded", "YES", "-TokenroomOpen", "tokenroom://widgets"], look: .dark)
            shoot("iphone-settings-widgets-dark")
            tap(settings, "My order")
            shoot("iphone-settings-widgets-own-order-dark")
            tap(settings, "Most urgent first")
            let first = settings.switches.firstMatch
            if first.waitForExistence(timeout: 3) {
                let knob = first.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
                knob.tap()
                Thread.sleep(forTimeInterval: 0.8)
                shoot("iphone-settings-widgets-one-off-dark")
                knob.tap()
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        if looks.contains(.light) {
            let app = launch(["-onboarded", "YES", "-TokenroomGallery", "lock"], look: .light)
            shoot("iphone-widgets-lock")
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-widgets-lock-scrolled")
        }
        for look in looks {
            let edge = launch(["-onboarded", "YES", "-TokenroomGallery", "edge"], look: look)
            shoot("iphone-widgets-edge\(look.suffix)")
            edge.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shoot("iphone-widgets-edge-scrolled\(look.suffix)")
            if look == .dark {
                edge.swipeUp()
                Thread.sleep(forTimeInterval: 0.8)
                shoot("iphone-widgets-edge-end-dark")
            }
        }
        if looks.contains(.dark) {
            _ = launch(["-onboarded", "YES", "-TokenroomGallery", "edge", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"], look: .dark)
            shoot("iphone-widgets-edge-large-text-dark")
        }
    }

    func testLiveActivity() {
        guard looks.contains(.dark) else { return }
        let activity = launch(["-onboarded", "YES", "-TokenroomGallery", "activity"], look: .dark)
        shoot("iphone-activity-dark")
        activity.swipeUp()
        Thread.sleep(forTimeInterval: 0.8)
        shoot("iphone-activity-scrolled-dark")
        activity.swipeUp()
        Thread.sleep(forTimeInterval: 0.8)
        shoot("iphone-activity-end-dark")
    }
}
