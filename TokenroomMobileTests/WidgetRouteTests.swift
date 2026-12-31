import ActivityKit
import CloudKit
import SwiftUI
import Synchronization
import UIKit
import WidgetKit
import XCTest
@testable import TokenroomMobile

@MainActor
final class WidgetRouteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ provider: Provider, origin: CollectorKind?, source: String = "mac") -> ReadingCache.Item {
        let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 40, resetsAt: now.addingTimeInterval(86_400))
        let reading = RelayProvider(
            id: provider.rawValue,
            name: provider.displayName,
            shortName: provider.shortName,
            monogram: provider.monogram,
            tint: provider.tintHex,
            state: "live",
            message: nil,
            checkedAt: now,
            fetchedAt: now,
            plan: nil,
            primaryWindowID: window.id,
            windows: [window]
        )
        return ReadingCache.Item(provider: reading, source: source, history: [:], origin: origin)
    }

    func testWidgetDoesNotAnnounceAStaleLimitInVisibleOrHiddenRows() {
        var sample = item(.claude, origin: .mac)
        sample.provider.windows[0].used = 100
        sample.provider.windows[0].observedAt = now.addingTimeInterval(-3600)
        var entry = ReadingsEntry(date: now, items: [item(.cursor, origin: .mac), sample], isSample: false, checkedAt: now)
        XCTAssertEqual(entry.limitReached(beyond: 1)?.id, sample.id)
        XCTAssertTrue(RowReading(sample, date: now).limitReached)
        entry.date = now.addingTimeInterval(1)
        XCTAssertNil(entry.limitReached(beyond: 1))
        XCTAssertFalse(RowReading(sample, date: entry.date).limitReached)
        sample.provider.windows.append(RelayWindow(id: "session", kind: "session", title: "Session", used: 25,
                                                   resetsAt: now.addingTimeInterval(3600), observedAt: now))
        entry.items[1] = sample
        XCTAssertNil(entry.limitReached(beyond: 1))
        XCTAssertEqual(RowReading(sample, date: entry.date).window?.id, "session")
    }

    func testWidgetAndBothRingsUseTheForecastForEachQuota() throws {
        var sample = item(.claude, origin: .mac)
        let week: Double = 604800
        sample.provider.windows[0].used = 65
        sample.provider.windows[0].resetsAt = now.addingTimeInterval(0.28 * week)
        sample.provider.windows.append(RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly",
                                                   used: 65, resetsAt: now.addingTimeInterval(0.28 * week)))
        for (elapsed, expected) in [(0.72, PaceTone.secondaryTrack), (0.61, .early(16)), (0.48, .early(50)), (0.17, .early(89))] {
            sample.provider.windows[1].resetsAt = now.addingTimeInterval((1 - elapsed) * week)
            let tracks = try XCTUnwrap(sample.provider.quotaTracks(now: now))
            let style = QuotaStyle(provider: sample.provider, tracks: tracks, outerPace: sample.pace(for: tracks.outer, now: now),
                                   innerPace: sample.pace(for: tracks.inner, now: now), date: now)
            XCTAssertEqual(style.tone(for: tracks.outer), .onTrack)
            XCTAssertEqual(style.tone(for: tracks.inner), expected)
            let row = RowReading(sample, date: now)
            XCTAssertEqual(row.tone, style.tone(for: try XCTUnwrap(row.window)))
        }
        sample.provider.windows[1].used = 100
        XCTAssertEqual(RowReading(sample, date: now).tone, .exhausted)
        sample.provider.state = "stale"
        XCTAssertEqual(RowReading(sample, date: now).tone, .unavailable)
    }

    func testRunOutAlertSurvivesUnchangedRedMeterAtForecastBoundary() throws {
        try checkFirstAlert(used: 60, startMinute: 14, endMinute: 16, leadSeconds: 640)
        try checkFirstAlert(used: 90, startMinute: 12, endMinute: 15, leadSeconds: 100)
    }

    private func checkFirstAlert(used: Double, startMinute: Double, endMinute: Double, leadSeconds: Double) throws {
        var sample = item(.claude, origin: .mac)
        let reset = now.addingTimeInterval((300 - startMinute) * 60)
        let window = RelayWindow(id: "session", kind: "session", title: "5-hour", used: used, resetsAt: reset)
        sample.provider.windows = [window]
        sample.provider.primaryWindowID = window.id
        func state(at time: Date) -> SessionActivityState {
            let tone = sample.provider.paceTone(for: window, pace: sample.pace(for: window, now: time), now: time)
            return SessionActivityState(used: window.used, resetsAt: reset, isStale: false, checkedAt: time, paceTone: tone)
        }
        let old = state(at: now)
        let later = now.addingTimeInterval((endMinute - startMinute) * 60)
        var new = state(at: later)
        let preferences = AlertPreferences()
        XCTAssertNil(AlertRules.runsOut(sample.provider, window: window, preferences: preferences, now: now))
        XCTAssertFalse(LiveActivityFreshness.needsUpdate(from: old, to: new, now: later))
        let runOut = try XCTUnwrap(sample.pace(for: window, now: later)?.currentRunOut)
        XCTAssertEqual(runOut.timeIntervalSince(later), leadSeconds, accuracy: 0.1)
        var disabled = preferences
        disabled.sessionRunsOut = false
        XCTAssertNil(LiveActivities.pendingAlert(from: old, to: &new, provider: sample.provider, window: window,
                                                 preferences: disabled, samples: [], now: later))
        XCTAssertFalse(LiveActivityFreshness.needsUpdate(from: old, to: new, now: later))
        XCTAssertNotNil(LiveActivities.pendingAlert(from: old, to: &new, provider: sample.provider, window: window,
                                                    preferences: preferences, samples: [], now: later))
        XCTAssertEqual(new.warnedRunsOut, true)
        XCTAssertTrue(LiveActivityFreshness.needsUpdate(from: old, to: new, now: later))
        var repeated = new
        XCTAssertNil(LiveActivities.pendingAlert(from: new, to: &repeated, provider: sample.provider, window: window,
                                                 preferences: preferences, samples: [], now: later))
        XCTAssertFalse(LiveActivityFreshness.needsUpdate(from: new, to: repeated, now: later))
    }

    func testTileDeemphasizesOnlyMarginalRunOutEstimates() throws {
        let reset = now.addingTimeInterval(302400)
        for used in [50.1, 65.0] {
            let pace = try XCTUnwrap(Pace.evaluate(used: used, kind: .weekly, resetsAt: reset, now: now))
            XCTAssertNotNil(pace.currentRunOut)
            XCTAssertEqual(pace.prominentRunOut(at: now) != nil, used == 65)
        }
    }

    func testEarlyRapidUseAndQuietCompanionHaveIndependentTones() throws {
        var sample = item(.claude, origin: .mac)
        let reset = now.addingTimeInterval(0.98 * 604800)
        sample.provider.windows[0].resetsAt = reset
        sample.provider.windows[0].used = 85
        sample.provider.windows.append(RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly", used: 3, resetsAt: reset))
        let tracks = try XCTUnwrap(sample.provider.quotaTracks(now: now))
        let style = QuotaStyle(provider: sample.provider, tracks: tracks, outerPace: nil, innerPace: nil, date: now)
        XCTAssertEqual(style.tone(for: tracks.outer), .early(99))
        XCTAssertEqual(style.tone(for: tracks.inner), .secondaryTrack)
        XCTAssertEqual(RowReading(sample, date: now).tone, .early(99))
        var unknown = tracks.outer
        unknown.resetsAt = nil
        XCTAssertEqual(sample.provider.paceTone(for: unknown, pace: nil, now: now), .unavailable)
        unknown.resetsAt = now
        XCTAssertEqual(sample.provider.paceTone(for: unknown, pace: nil, now: now), .unavailable)
    }

    func testFollowAndActivityUpdateUseTheSameRecentHistoryAsTheWidget() throws {
        var sample = item(.cursor, origin: .mac)
        let reset = now.addingTimeInterval(6 * 3600)
        let window = RelayWindow(id: "cycle", kind: "monthly", title: "This cycle", used: 80, resetsAt: reset)
        sample.provider.windows = [window]
        sample.provider.primaryWindowID = window.id
        var history = UsageHistory(endingAt: now)
        for (index, used) in [40.0, 60, 80].enumerated() {
            history.record(used, at: now.addingTimeInterval(Double(index - 2) * 3600))
        }
        sample.history[window.id] = history
        let widget = RowReading(sample, date: now)
        XCTAssertEqual(widget.tone, .early(83))
        let cache = ReadingCache(savedAt: now, isSample: false, items: [sample])
        let follow = try XCTUnwrap(cache.mostUrgentToFollow(at: now))
        XCTAssertEqual(follow.provider.paceTone(for: follow.window, pace: follow.pace, now: now), widget.tone)
        let samples = try XCTUnwrap(LiveActivities.readingSamples(cache.items)[sample.provider.id]?[window.id])
        let update = UsageRanking.pace(for: window, isStale: false, samples: samples, now: now)
        XCTAssertEqual(sample.provider.paceTone(for: window, pace: update, now: now), widget.tone)
        XCTAssertEqual(PaceTone.reading(used: 80, pace: UsageRanking.pace(for: window, isStale: false, samples: [], now: now), now: now), .onTrack)
    }

    func testCriticalPercentIsIndependentOfPaceAndWarningsFollowFreshness() {
        var state = SessionActivityState(used: 95, resetsAt: now.addingTimeInterval(360), isStale: false,
                                         checkedAt: now, paceTone: .onTrack)
        XCTAssertEqual(state.percentColor, TokenroomTokens.criticalText)
        XCTAssertEqual(state.meterColor, TokenroomTokens.usageHealthy)
        state.paceTone = .early(83)
        XCTAssertTrue(state.accessibilityPercent.contains("high risk"))
        XCTAssertFalse(state.shown(isStale: true, now: now).accessibilityPercent.contains("high risk"))
    }

    func testLiveActivityOnlyAnnouncesFullUsageAtTheActualLimit() {
        var state = SessionActivityState(used: 99.6, resetsAt: now.addingTimeInterval(360), isStale: false)
        XCTAssertEqual(state.percentText, "<100%")
        XCTAssertEqual(state.accessibilityPercent, "<100 percent used")
        state.used = 100
        XCTAssertEqual(state.percentText, "100%")
        XCTAssertEqual(state.accessibilityPercent, "100 percent used")
    }

    func testHistoryDotDoesNotCarryPaceAcrossAReset() {
        let window = RelayWindow(id: "session", kind: "session", title: "5-hour", used: 8, resetsAt: now.addingTimeInterval(16000))
        var history = UsageHistory(endingAt: now)
        history.record(8, at: now)
        XCTAssertEqual(PaceTone.onTrack.historyColor(for: window, history: history), TokenroomTokens.usageHealthy)
        history.windowResetsAt = now
        XCTAssertNil(PaceTone.onTrack.historyColor(for: window, history: history))
        history.windowResetsAt = window.resetsAt
        history.record(100, at: now)
        XCTAssertNil(PaceTone.onTrack.historyColor(for: window, history: history))
    }

    func testLiveActivityKeepsItsToneAndFadesOnReset() throws {
        let state = SessionActivityState(used: 65, resetsAt: now.addingTimeInterval(90), isStale: false,
                                         checkedAt: now, paceTone: .early(50))
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SessionActivityState.self, from: encoded)
        XCTAssertEqual(decoded.meterColor, PaceTone.early(50).color())
        XCTAssertEqual(decoded.shown(isStale: true, now: now).meterColor, .secondary)
        XCTAssertEqual(decoded.shown(isStale: false, now: state.resetsAt).meterColor, .secondary)
        var legacy = state
        legacy.paceTone = nil
        let restored = try JSONDecoder().decode(SessionActivityState.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(restored.meterColor, PaceTone.unavailable.color())
    }

    func testLiveActivityKeylineUsesRiskColorAndStatusCueStaysHonest() {
        func assertSameColor(_ actual: Color, _ expected: Color, file: StaticString = #filePath, line: UInt = #line) {
            for style: UIUserInterfaceStyle in [.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                XCTAssertEqual(
                    UIColor(actual).resolvedColor(with: traits),
                    UIColor(expected).resolvedColor(with: traits),
                    file: file,
                    line: line
                )
            }
        }
        let darkBrand = SessionActivityAttributes(
            providerID: Provider.vercelGateway.rawValue,
            providerName: Provider.vercelGateway.displayName,
            shortName: Provider.vercelGateway.shortName,
            monogram: Provider.vercelGateway.monogram,
            tint: Provider.vercelGateway.tintHex,
            windowID: "session",
            windowTitle: "5-hour"
        )
        let onPace = SessionActivityState(used: 22, resetsAt: now.addingTimeInterval(3600), isStale: false, checkedAt: now, paceTone: .onTrack)
        assertSameColor(SessionActivityIslandStyle.keylineColor(attributes: darkBrand, state: onPace), TokenroomTokens.usageHealthy)
        XCTAssertNil(onPace.statusCue)

        let second = SessionActivityState(used: 22, resetsAt: now.addingTimeInterval(3600), isStale: false, checkedAt: now, paceTone: .secondaryTrack)
        assertSameColor(SessionActivityIslandStyle.keylineColor(attributes: darkBrand, state: second), PaceTone.secondaryTrack.color())
        XCTAssertNil(second.statusCue)

        let ahead = SessionActivityState(used: 84, resetsAt: now.addingTimeInterval(3600), isStale: false, checkedAt: now, paceTone: .early(65))
        assertSameColor(SessionActivityIslandStyle.keylineColor(attributes: darkBrand, state: ahead), PaceTone.early(65).color())
        XCTAssertEqual(ahead.statusCue?.text, "Ahead")

        let highRisk = SessionActivityState(used: 84, resetsAt: now.addingTimeInterval(3600), isStale: false, checkedAt: now, paceTone: .early(85))
        XCTAssertEqual(highRisk.statusCue?.text, "High risk")

        let near = SessionActivityState(used: 85, resetsAt: now.addingTimeInterval(3600), isStale: false, checkedAt: now, paceTone: .onTrack)
        XCTAssertEqual(near.statusCue?.text, "Near limit")

        let reached = SessionActivityState(used: 100, resetsAt: now.addingTimeInterval(3600), isStale: false, checkedAt: now, paceTone: .exhausted)
        assertSameColor(SessionActivityIslandStyle.keylineColor(attributes: darkBrand, state: reached), TokenroomTokens.usageCritical)
        XCTAssertEqual(reached.statusCue?.text, "Limit reached")

        let stale = reached.shown(isStale: true, now: now)
        assertSameColor(SessionActivityIslandStyle.keylineColor(attributes: darkBrand, state: stale), .secondary)
        XCTAssertNil(stale.statusCue)

        let awaiting = reached.shown(isStale: false, now: reached.resetsAt)
        assertSameColor(SessionActivityIslandStyle.keylineColor(attributes: darkBrand, state: awaiting), .secondary)
        XCTAssertNil(awaiting.statusCue)
    }

    func testLiveActivityStatusCuePrioritizesNearLimitOverAheadWhenCritical() {
        for (used, early) in [(91.0, 40), (95.0, 58), (97.0, 50), (99.0, 67)] {
            let state = SessionActivityState(
                used: used,
                resetsAt: now.addingTimeInterval(3600),
                isStale: false,
                checkedAt: now,
                paceTone: .early(early)
            )
            XCTAssertEqual(state.statusCue?.text, "Near limit", "used=\(used) early=\(early)")
            for style: UIUserInterfaceStyle in [.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                XCTAssertEqual(
                    state.statusCue.map { UIColor($0.color).resolvedColor(with: traits) },
                    UIColor(TokenroomTokens.criticalText).resolvedColor(with: traits),
                    "used=\(used) early=\(early)"
                )
            }
        }
    }

    func testPlansSignedInOnThisIPhoneOpenTheApp() {
        for provider in [Provider.openai, .grok, .cursor, .grokBot] {
            XCTAssertTrue(UsageWidgetView.opensAppToRefresh([item(provider, origin: .thisPhone)]), provider.rawValue)
        }
        XCTAssertTrue(UsageWidgetView.opensAppToRefresh([item(.cursor, origin: nil, source: MobileStore.localLabel)]))
        XCTAssertTrue(UsageWidgetView.opensAppToRefresh([item(.copilot, origin: .thisPhone), item(.grokBot, origin: .thisPhone)]))
    }

    func testOtherReadingsKeepTheInPlaceRefresh() {
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh([ReadingCache.Item]()))
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh([item(.copilot, origin: .thisPhone), item(.openrouter, origin: .thisPhone)]))
        for origin in [CollectorKind.mac, .otherPhone] {
            XCTAssertFalse(UsageWidgetView.opensAppToRefresh([item(.openai, origin: origin), item(.cursor, origin: origin)]), origin.rawValue)
        }
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh([item(.claude, origin: .thisPhone)]))
    }

    func testOnlyShownItemsDecide() {
        let entry = ReadingsEntry(date: now, items: [item(.copilot, origin: .thisPhone), item(.cursor, origin: .thisPhone)], isSample: false, checkedAt: now)
        XCTAssertFalse(UsageWidgetView.opensAppToRefresh(entry.items.prefix(1)))
        XCTAssertTrue(UsageWidgetView.opensAppToRefresh(entry.items.prefix(2)))
    }

    func testOpenAppRefreshActionUsesOpenAppSymbol() {
        XCTAssertEqual(UsageWidgetView.refreshActionSymbol(opensApp: true), "arrow.up.forward.app")
        XCTAssertEqual(UsageWidgetView.refreshActionSymbol(opensApp: false), "arrow.clockwise")
    }

    func testLockScreenWidgetsAllowLargerDynamicTypeThanHomeScreenWidgets() {
        let homeCap = UsageWidgetView.maxDynamicTypeSize(for: .systemMedium)
        for home in [WidgetFamily.systemSmall, .systemMedium, .systemLarge] {
            XCTAssertEqual(UsageWidgetView.maxDynamicTypeSize(for: home), homeCap)
            XCTAssertGreaterThanOrEqual(UsageWidgetView.maxDynamicTypeSize(for: home), .xLarge)
        }
        for accessory in [WidgetFamily.accessoryCircular, .accessoryRectangular, .accessoryInline] {
            XCTAssertGreaterThan(UsageWidgetView.maxDynamicTypeSize(for: accessory), homeCap)
        }
    }

    func testCompactPairedTileNamesFullLimitResetAndBlockedExtraLimit() throws {
        let day: TimeInterval = 86_400
        let hour: TimeInterval = 3600
        var antigravity = item(.antigravity, origin: .mac)
        antigravity.provider.primaryWindowID = "gemini-weekly"
        antigravity.provider.windows = [
            RelayWindow(id: "gemini-weekly", kind: "weekly", title: "Gemini weekly", used: 38, resetsAt: now.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
            RelayWindow(id: "3p-weekly", kind: "weekly", title: "Other models weekly", used: 100, resetsAt: now.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
            RelayWindow(id: "gemini-5h", kind: "session", title: "Gemini session", used: 100, resetsAt: now.addingTimeInterval(95 * 60), periodSec: 5 * hour),
        ]
        let agReading = RowReading(antigravity, date: now)
        let agLayout = try XCTUnwrap(UsageWidgetView.compactPairedTileLayout(for: agReading))
        XCTAssertTrue(agLayout.showsLimitHeader)
        XCTAssertEqual(agLayout.limitTitle, "Other weekly")
        XCTAssertEqual(agLayout.resetWindowID, "3p-weekly")
        XCTAssertEqual(agLayout.extraTitle, "Gemini 5h")

        var claude = item(.claude, origin: .mac)
        claude.provider.windows = [
            RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 64, resetsAt: now.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
            RelayWindow(id: "limit-opus", kind: "weekly", title: "Opus weekly", used: 100, resetsAt: now.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
            RelayWindow(id: "session", kind: "session", title: "Session", used: 18, resetsAt: now.addingTimeInterval(2 * hour + 10 * 60), periodSec: 5 * hour),
        ]
        let claudeReading = RowReading(claude, date: now)
        let claudeLayout = try XCTUnwrap(UsageWidgetView.compactPairedTileLayout(for: claudeReading))
        XCTAssertTrue(claudeLayout.showsLimitHeader)
        XCTAssertEqual(claudeLayout.limitTitle, "Opus weekly")
        XCTAssertEqual(claudeLayout.resetWindowID, "limit-opus")
        XCTAssertNil(claudeLayout.extraTitle)
    }

    func testOpenLinkTargetsUsageWithoutParameters() {
        XCTAssertEqual(DeepLink.usage.url.absoluteString, "tokenroom://usage")
        XCTAssertNil(DeepLink.usage.url.query())
    }

    func testCursorSecondaryWindowNeverRepeatsTheDerivedCycleOrVisibleBalance() throws {
        var plan = item(.cursor, origin: .mac)
        plan.provider.primaryWindowID = "cycle"
        let end = now.addingTimeInterval(86400)
        plan.provider.windows = [
            RelayWindow(id: "cycle", kind: "billingCycle", title: "This cycle", used: 55, resetsAt: end),
            RelayWindow(id: "cursor-models", kind: "pool", title: "Cursor Models", used: 55, resetsAt: end),
            RelayWindow(id: "other-models", kind: "pool", title: "Other Models", used: 32, resetsAt: end),
        ]
        let normal = RowReading(plan, date: now)
        XCTAssertEqual(normal.window?.id, "cursor-models")
        XCTAssertEqual(normal.secondaryWindow(date: now)?.id, "other-models")
        plan.provider.windows[0].used = 100
        plan.provider.windows[1].used = 100
        let full = RowReading(plan, date: now)
        XCTAssertEqual(full.pair?.leftText, "68% left")
        XCTAssertNil(full.secondaryWindow(date: now))
        plan.provider.windows.removeLast()
        XCTAssertNil(RowReading(plan, date: now).secondaryWindow(date: now))
        XCTAssertNil(UsageRanking.limitWarning(for: plan.provider, now: now))
        XCTAssertNil(ReadingText.attention(plan.provider, now: now))
        XCTAssertEqual(plan.provider.leadWindow(now: end)?.id, "cursor-models")
        XCTAssertEqual(ReadingText.attention(plan.provider, now: end), "Reset · awaiting reading")
    }

    func testOnlyANewerLiveCodexReadingCanRemoveAFollowedSession() {
        var provider = item(.openai, origin: .mac).provider
        let previous = now.addingTimeInterval(-60)
        XCTAssertTrue(LiveActivities.removedCodexSession(in: [provider], since: previous, now: now))
        XCTAssertFalse(LiveActivities.removedCodexSession(in: [], since: previous, now: now))
        XCTAssertFalse(LiveActivities.removedCodexSession(in: [provider], since: now.addingTimeInterval(10), now: now))
        provider.state = "stale"
        XCTAssertFalse(LiveActivities.removedCodexSession(in: [provider], since: previous, now: now))
        provider.state = "live"
        provider.windows.append(RelayWindow(id: "session", kind: "session", title: "Session", used: 0, resetsAt: now.addingTimeInterval(18000)))
        XCTAssertFalse(LiveActivities.removedCodexSession(in: [provider], since: previous, now: now))
    }

    func testALiveActivityFollowsARenamedLimitAndEndsWhenItCannotTell() throws {
        let reset = now.addingTimeInterval(3 * 3600)
        let previous = now.addingTimeInterval(-60)
        func check(_ provider: Provider, old: String, new: String, title: String) throws {
            var plan = item(provider, origin: .mac).provider
            plan.windows.append(RelayWindow(id: new, kind: "weekly", title: title, used: 96, resetsAt: reset, periodSec: 7 * 86_400))
            let renamed = try XCTUnwrap(plan.windows.last)
            func attributes(_ id: String, _ title: String) -> SessionActivityAttributes {
                SessionActivityAttributes(providerID: plan.id, providerName: plan.name, shortName: plan.shortName,
                                          monogram: plan.monogram, tint: plan.tint, windowID: id, windowTitle: title)
            }
            let followed = attributes(old, title)
            let content = SessionActivityState(used: 90, resetsAt: reset, isStale: false, checkedAt: previous)
            XCTAssertTrue(LiveActivities.matches(followed, provider: plan, window: renamed))
            XCTAssertTrue(LiveActivities.isFollowing(followed, activityState: .active, content: content, provider: plan, window: renamed, now: now))
            XCTAssertFalse(LiveActivities.matches(followed, provider: plan, window: plan.windows[0]))
            XCTAssertFalse(LiveActivities.lostRenamedLimit(followed, in: [plan], since: previous, now: now))
            XCTAssertEqual(LiveActivities.followedWindow(followed, content: content, provider: plan, now: now)?.id, new)

            let gone = attributes(old, "Another limit")
            XCTAssertFalse(LiveActivities.matches(gone, provider: plan, window: renamed))
            XCTAssertTrue(LiveActivities.lostRenamedLimit(gone, in: [plan], since: previous, now: now))
            XCTAssertFalse(LiveActivities.lostRenamedLimit(gone, in: [], since: previous, now: now))
            XCTAssertFalse(LiveActivities.lostRenamedLimit(gone, in: [plan], since: now.addingTimeInterval(10), now: now))
            XCTAssertFalse(LiveActivities.lostRenamedLimit(attributes("weekly", "Another limit"), in: [plan], since: previous, now: now))
            var stale = plan
            stale.state = "stale"
            XCTAssertFalse(LiveActivities.lostRenamedLimit(gone, in: [stale], since: previous, now: now))
            plan.windows.append(RelayWindow(id: "\(new)-2", kind: "weekly", title: title, used: 10, resetsAt: reset))
            if provider == .claude {
                XCTAssertTrue(LiveActivities.lostRenamedLimit(followed, in: [plan], since: previous, now: now), "Two limits share the title")
            }
        }
        try check(.claude, old: "limit-0", new: "limit-fable", title: "Fable weekly")
        try check(.openai, old: "extra-0-weekly", new: "extra-spark-weekly", title: "Spark")
    }

    func testFollowUsesTheDisplayedCursorPoolInsteadOfTheDerivedCycle() {
        var plan = item(.cursor, origin: .mac)
        let reset = now.addingTimeInterval(7200)
        plan.provider.primaryWindowID = "cycle"
        plan.provider.windows = [
            RelayWindow(id: "cycle", kind: "billingCycle", title: "This cycle", used: 100, resetsAt: reset),
            RelayWindow(id: "cursor-models", kind: "pool", title: "Cursor Models", used: 32, resetsAt: reset),
            RelayWindow(id: "other-models", kind: "pool", title: "Other Models", used: 100, resetsAt: reset),
        ]
        let cache = ReadingCache(savedAt: now, isSample: false, items: [plan])
        XCTAssertEqual(LiveActivities.candidate(in: plan.provider, now: now)?.id, "other-models")
        XCTAssertEqual(cache.mostUrgentToFollow(at: now)?.window.id, "other-models")
        plan.provider.windows[1].used = 0
        plan.provider.windows[2].used = 0
        XCTAssertEqual(LiveActivities.candidate(in: plan.provider, now: now)?.id, "cycle")
    }

    func testFollowRequiresTheCurrentActivityForThatWindowEvenWhenResetTimesMatch() {
        var provider = item(.claude, origin: .mac).provider
        let reset = now.addingTimeInterval(3600)
        provider.windows[0].resetsAt = reset
        provider.windows[0].used = 95
        let week = provider.windows[0]
        let session = RelayWindow(id: "session", kind: "session", title: "Session", used: 25, resetsAt: reset)
        provider.windows.append(session)
        let attributes = SessionActivityAttributes(providerID: provider.id, providerName: provider.name,
                                                   shortName: provider.shortName, monogram: provider.monogram, tint: provider.tint,
                                                   windowID: session.id, windowTitle: session.displayTitle)
        var content = SessionActivityState(used: session.used, resetsAt: reset, isStale: false, checkedAt: now)
        func follows(_ window: RelayWindow, _ state: ActivityState = .active) -> Bool {
            LiveActivities.isFollowing(attributes, activityState: state, content: content, provider: provider, window: window, now: now)
        }
        XCTAssertTrue(follows(session))
        XCTAssertFalse(follows(week))
        XCTAssertTrue(LiveActivities.matches(attributes, provider: provider, window: week, replacing: true))
        XCTAssertFalse(follows(session, .stale))
        content.checkedAt = now.addingTimeInterval(-3601)
        XCTAssertFalse(follows(session))
        content.checkedAt = now
        content.resetsAt = now
        XCTAssertFalse(follows(session))
        provider.windows[1].observedAt = now.addingTimeInterval(-3601)
        XCTAssertEqual(LiveActivities.candidate(in: provider, now: now)?.id, week.id)
        provider.state = "stale"
        XCTAssertNil(LiveActivities.candidate(in: provider, now: now))
    }

    func testTheMenuKnowsWhichLimitIsFollowedEvenWhenItsReadingIsOld() {
        var provider = item(.claude, origin: .mac).provider
        let reset = now.addingTimeInterval(3600)
        provider.windows.append(RelayWindow(id: "session", kind: "session", title: "Session", used: 25, resetsAt: reset))
        let attributes = SessionActivityAttributes(providerID: provider.id, providerName: provider.name,
                                                   shortName: provider.shortName, monogram: provider.monogram, tint: provider.tint,
                                                   windowID: "session", windowTitle: "5-hour")
        var content = SessionActivityState(used: 25, resetsAt: reset, isStale: true, checkedAt: now.addingTimeInterval(-7200))
        func followed() -> String? { LiveActivities.followedWindow(attributes, content: content, provider: provider, now: now)?.id }
        XCTAssertEqual(followed(), "session")
        provider.state = "stale"
        XCTAssertEqual(followed(), "session")
        content.resetsAt = now
        XCTAssertNil(followed(), "A countdown that ended is not being followed")
        content.resetsAt = reset
        content.awaitingReading = true
        XCTAssertNil(followed())
        content.awaitingReading = nil
        XCTAssertNil(LiveActivities.followedWindow(attributes, content: content, provider: item(.openai, origin: .mac).provider, now: now))
    }

    func testFollowingReplacesAStaleOrPastActivityAndNeverACurrentOne() {
        var provider = item(.claude, origin: .mac).provider
        let reset = now.addingTimeInterval(3600)
        let week = provider.windows[0]
        provider.windows.append(RelayWindow(id: "session", kind: "session", title: "Session", used: 25, resetsAt: reset, periodSec: 5 * 3600))
        func attributes(_ window: RelayWindow) -> SessionActivityAttributes {
            SessionActivityAttributes(providerID: provider.id, providerName: provider.name, shortName: provider.shortName,
                                      monogram: provider.monogram, tint: provider.tint, windowID: window.id, windowTitle: window.displayTitle)
        }
        let session = attributes(provider.windows[1])
        func keeps(_ attributes: SessionActivityAttributes, _ state: ActivityState, _ content: SessionActivityState) -> Bool {
            LiveActivities.keeps(attributes, activityState: state, content: content, provider: provider, now: now)
        }
        func menu(_ state: ActivityState, _ content: SessionActivityState) -> String? {
            LiveActivities.followedWindow(session, activityState: state, content: content, provider: provider, now: now)?.id
        }
        let current = SessionActivityState(used: 25, resetsAt: reset, isStale: false, checkedAt: now)
        XCTAssertTrue(keeps(session, .active, current))
        XCTAssertEqual(menu(.active, current), "session")
        let chosen = SessionActivityState(used: week.used, resetsAt: week.resetsAt ?? reset, isStale: false, checkedAt: now)
        XCTAssertTrue(keeps(attributes(week), .active, chosen), "Another limit the user chose stays")

        let old = SessionActivityState(used: 25, resetsAt: reset, isStale: false, checkedAt: now.addingTimeInterval(-7200))
        XCTAssertFalse(keeps(session, .stale, old))
        XCTAssertFalse(keeps(session, .active, old))
        XCTAssertEqual(menu(.stale, old), "session", "It is still on the Lock Screen, so the menu can stop it")

        let earlierVersion = SessionActivityState(used: 25, resetsAt: reset, isStale: false, checkedAt: nil)
        XCTAssertFalse(keeps(session, .stale, earlierVersion))
        XCTAssertNil(menu(.stale, earlierVersion), "It only says Reset, awaiting reading")

        provider.windows[1] = RelayWindow(id: "session", kind: "session", title: "Session", used: 5, resetsAt: now.addingTimeInterval(5 * 3600), periodSec: 5 * 3600)
        let past = SessionActivityState(used: 95, resetsAt: now.addingTimeInterval(1800), isStale: false, checkedAt: now)
        XCTAssertFalse(keeps(session, .active, past))
        XCTAssertNil(menu(.active, past))
    }

    func testChangingTheFollowedWindowPreservesIndependentGrokExtraActivity() {
        var provider = item(.grok, origin: .mac).provider
        provider.windows[0].id = "primary"
        provider.primaryWindowID = "primary"
        let extra = RelayWindow(id: "on-demand", kind: "pool", title: "Extra", used: 90, resetsAt: now.addingTimeInterval(3600))
        provider.windows.append(extra)
        let attributes = SessionActivityAttributes(providerID: provider.id, providerName: provider.name,
                                                   shortName: provider.shortName, monogram: provider.monogram, tint: provider.tint,
                                                   windowID: extra.id, windowTitle: extra.displayTitle)
        XCTAssertTrue(LiveActivities.matches(attributes, provider: provider, window: extra, replacing: true))
        XCTAssertFalse(LiveActivities.matches(attributes, provider: provider, window: provider.windows[0], replacing: true))
    }

    func testRunningDevinLiveActivityContinuesAcrossWeeklyToUsageMigration() {
        let reset = now.addingTimeInterval(4 * 3600)
        var provider = item(.devin, origin: .mac).provider
        let usage = RelayWindow(id: "usage", kind: "pool", title: "Usage", used: 96, resetsAt: reset)
        provider.primaryWindowID = "usage"
        provider.windows = [usage]
        let attributes = SessionActivityAttributes(
            providerID: Provider.devin.rawValue,
            providerName: Provider.devin.displayName,
            shortName: Provider.devin.shortName,
            monogram: Provider.devin.monogram,
            tint: Provider.devin.tintHex,
            windowID: "weekly",
            windowTitle: "Weekly",
            windowSeconds: 7 * 86_400
        )
        let oldState = SessionActivityState(used: 85, resetsAt: reset, isStale: false, checkedAt: now.addingTimeInterval(-60))
        XCTAssertTrue(LiveActivities.matches(attributes, provider: provider, window: usage))
        XCTAssertTrue(LiveActivities.isFollowing(attributes, activityState: .active, content: oldState, provider: provider, window: usage, now: now))
        XCTAssertEqual([provider].reading(for: attributes.providerID, windowID: attributes.windowID, provider: \.self)?.id, Provider.devin.rawValue)
        var nextState = SessionActivityState(used: usage.used, resetsAt: reset, isStale: false, checkedAt: now)
        var prefs = AlertPreferences()
        prefs.quietHours = false
        let alert = LiveActivities.pendingAlert(from: oldState, to: &nextState, provider: provider, window: usage, preferences: prefs, samples: [], now: now)
        XCTAssertNotNil(alert)
        var repeatState = nextState
        let repeated = LiveActivities.pendingAlert(from: nextState, to: &repeatState, provider: provider, window: usage, preferences: prefs, samples: [], now: now)
        XCTAssertNil(repeated)
    }

    func testAntigravityKeepsEachBlockedSessionWithItsOwnWeek() throws {
        var plan = item(.antigravity, origin: .mac)
        let reset = now.addingTimeInterval(3600)
        plan.provider.primaryWindowID = "gemini-weekly"
        plan.provider.windows = [
            RelayWindow(id: "gemini-weekly", kind: "weekly", title: "Gemini weekly", used: 38, resetsAt: reset),
            RelayWindow(id: "gemini-5h", kind: "session", title: "Gemini session", used: 100, resetsAt: reset),
            RelayWindow(id: "3p-weekly", kind: "weekly", title: "Other models weekly", used: 100, resetsAt: reset),
            RelayWindow(id: "3p-5h", kind: "session", title: "Other models session", used: 10, resetsAt: reset),
        ]
        let gemini = try XCTUnwrap(RowReading(plan, date: now).pair)
        XCTAssertEqual(gemini.compactReachedName, "Other")
        XCTAssertEqual(gemini.blockedSession?.id, "gemini-5h")
        XCTAssertEqual(gemini.leftText, "62% left")
        plan.provider.windows[3].used = 100
        let both = try XCTUnwrap(RowReading(plan, date: now).pair)
        XCTAssertEqual(both.compactReachedName, "Other+5h")
        XCTAssertEqual(both.blockedSession?.id, "gemini-5h")
        XCTAssertTrue(both.weeklyDescription.contains("Gemini 5-hour limit reached"))
        XCTAssertTrue(both.weeklyDescription.contains("Other models 5-hour limit reached"))
        plan.provider.windows[0].used = 100
        plan.provider.windows[1].used = 2
        plan.provider.windows[2].used = 40
        let other = try XCTUnwrap(RowReading(plan, date: now).pair)
        XCTAssertEqual(other.compactReachedName, "Gemini")
        XCTAssertEqual(other.blockedSession?.id, "3p-5h")
        XCTAssertEqual(other.leftText, "60% left")
        plan.provider.windows[3].resetsAt = now
        let reopened = try XCTUnwrap(RowReading(plan, date: now).pair)
        XCTAssertEqual(reopened.otherName, "Other")
        XCTAssertNil(reopened.blockedSession)
    }

    func testFiveHourLimitKeepsItsOwnResetAndTheWeeklyReading() throws {
        var plan = item(.claude, origin: .mac)
        let reset = now.addingTimeInterval(5300)
        plan.provider.windows += [
            RelayWindow(id: "session", kind: "session", title: "Session", used: 100, resetsAt: reset, periodSec: 18000),
            RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly", used: 38, resetsAt: now.addingTimeInterval(86000)),
        ]
        let row = RowReading(plan, date: now)
        XCTAssertEqual(row.limitTitle, "5h")
        XCTAssertEqual(row.window?.resetsAt, reset)
        XCTAssertEqual(row.secondaryWindow(date: now)?.id, "weekly")
        XCTAssertEqual(row.pair?.balanceTitle, "Fable")
        XCTAssertEqual(row.pair?.leftText, "62% left")
        XCTAssertEqual(ReadingsEntry(date: now, items: [plan], isSample: false, checkedAt: now).checkedAt(first: 1), now)
        plan.provider.windows[1].resetsAt = now
        XCTAssertNil(RowReading(plan, date: now).pair)
    }

    func testCompactRowNamesAnAdditionalWeeklyLimitWithoutASession() {
        var plan = item(.claude, origin: .mac)
        plan.provider.windows[0].used = 100
        plan.provider.windows += [
            RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly", used: 38, resetsAt: now.addingTimeInterval(86_400)),
            RelayWindow(id: "seven_day_sonnet", kind: "weekly", title: "Sonnet weekly", used: 100, resetsAt: now.addingTimeInterval(86_400)),
        ]
        let row = RowReading(plan, date: now)
        XCTAssertEqual(row.compactExtraTitle, "Sonnet")
        XCTAssertEqual(row.secondaryWindow(date: now)?.id, "seven_day_sonnet")
        XCTAssertEqual(row.pair?.leftText, "62% left")
    }

    func testWidgetShowsRemainingWeekAlongsideTheSessionLimit() throws {
        var plan = item(.claude, origin: .mac)
        plan.provider.windows.append(RelayWindow(id: "limit-0", kind: "weekly", title: "Fable weekly",
                                                  used: 100, resetsAt: now.addingTimeInterval(86_400)))
        let pair = try XCTUnwrap(RowReading(plan, date: now).pair)
        XCTAssertEqual(pair.fullName, "Fable")
        XCTAssertEqual(pair.otherName, "Weekly")
        XCTAssertEqual(pair.leftText, "60% left")

        plan.provider.windows.insert(RelayWindow(id: "session", kind: "session", title: "Session",
                                                 used: 100, resetsAt: now.addingTimeInterval(3600)), at: 1)
        let session = RowReading(plan, date: now)
        XCTAssertEqual(session.window?.id, "session")
        XCTAssertTrue(session.limitReached)
        XCTAssertEqual(session.limitTitle, "5h")
        XCTAssertEqual(session.additionalLimit?.id, "limit-0")
        XCTAssertEqual(session.compactExtraTitle, "Fable")
        XCTAssertEqual(session.additionalLimit?.resetsAt, now.addingTimeInterval(86_400))
        XCTAssertEqual(session.pair?.blockedSession?.id, "session")
        XCTAssertEqual(session.pair?.leftText, "60% left")
        XCTAssertEqual(session.pair?.fullSessions.first?.id, "session")
        plan.provider.windows[0].used = 100
        plan.provider.windows[2].used = 37.5
        let reversed = RowReading(plan, date: now)
        XCTAssertEqual(reversed.window?.id, "weekly")
        XCTAssertEqual(reversed.limitTitle, "Weekly")
        XCTAssertEqual(reversed.compactExtraTitle, "5h")
        XCTAssertEqual(reversed.additionalLimit?.resetsAt, now.addingTimeInterval(3600))
        XCTAssertEqual(reversed.secondaryWindow(date: now)?.id, "session")
        XCTAssertEqual(reversed.pair?.fullSessions.first?.id, "session")
        XCTAssertEqual(reversed.pair?.leftText, "62% left")
        XCTAssertNil(reversed.pendingCaption)
        plan.provider.windows[1].resetsAt = now
        let afterReset = RowReading(plan, date: now)
        XCTAssertNil(afterReset.pair?.fullSessions.first)
        XCTAssertEqual(afterReset.pair?.leftText, "62% left")
        XCTAssertEqual(afterReset.attention(at: now), "5-hour · Reset · awaiting reading")
        XCTAssertTrue(afterReset.checkDescription(at: now).contains("5-hour · Reset · awaiting reading"))
        plan.provider.windows[1].resetsAt = now.addingTimeInterval(18_000)
        plan.provider.windows[1].used = 3
        XCTAssertNil(RowReading(plan, date: now).pendingCaption)
    }

    func testWidgetRefresherDoesNotRetrySourcesAfterFailedHedgeAndHonorsSingleBudget() async {
        let now = self.now
        let macItem = item(.claude, origin: .mac)
        let envelope = RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: now.addingTimeInterval(-300), providers: [macItem.provider])
        let source = RelayMerge.Source(id: "src-mac", label: "Mac", envelope: envelope, kind: .mac)
        var previous = ReadingCache(savedAt: now.addingTimeInterval(-300), isSample: false, items: [macItem])
        previous.relaySnapshot = .init(checkedAt: now.addingTimeInterval(-300), sources: [.init(source)])

        let failedCalls = Mutex(0)
        let failed = await WidgetRefresher.readRelay(
            previous: previous,
            now: now,
            budget: 0.3,
            completeShare: 0.08,
            hedgeDelay: 0.01,
            accountStatus: { .available },
            contents: { _ in
                try await Task.sleep(for: .seconds(5))
                return CloudRelay.Contents(sources: [], histories: [:])
            },
            sources: { _ in
                failedCalls.withLock { $0 += 1 }
                throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 60.0])
            },
            clock: { now }
        )
        XCTAssertEqual(failedCalls.withLock { $0 }, 1, "WidgetRefresher must not call sources again after a failed hedge")
        XCTAssertNil(failed.contents)
        XCTAssertEqual(failed.retryAt, now.addingTimeInterval(60), "Retry-After from the failed hedge must be preserved")

        let hungCalls = Mutex(0)
        let started = Date()
        let timedOut = await WidgetRefresher.readRelay(
            previous: previous,
            now: now,
            budget: 0.12,
            completeShare: 0.06,
            hedgeDelay: 0.01,
            accountStatus: { .available },
            contents: { _ in
                try await Task.sleep(for: .seconds(5))
                return CloudRelay.Contents(sources: [], histories: [:])
            },
            sources: { _ in
                hungCalls.withLock { $0 += 1 }
                try await Task.sleep(for: .seconds(5))
                return CloudRelay.SourceRead(sources: [], missing: [])
            },
            clock: { now }
        )
        XCTAssertEqual(hungCalls.withLock { $0 }, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.8)
        XCTAssertNil(timedOut.contents)
        XCTAssertNotNil(timedOut.retryAt)
    }

    func testWidgetTimelineEvaluatesEachUniqueDateOnce() {
        let specs: [(Provider, Double, TimeInterval, TimeInterval)] = [
            (.claude, 90, 2700, -1200),
            (.openai, 78, 5400, -1500),
            (.cursor, 66, 8100, -1800),
            (.grok, 58, 10_800, -2100),
            (.copilot, 48, 13_500, -2400),
            (.devin, 40, 16_200, -2700),
            (.openrouter, 32, 18_900, -3000),
            (.antigravity, 92, 7200, -3300),
        ]
        let items: [ReadingCache.Item] = specs.enumerated().map { index, spec in
            var entry = item(spec.0, origin: .mac)
            let checked = now.addingTimeInterval(spec.3)
            entry.provider.checkedAt = checked
            entry.provider.fetchedAt = checked
            entry.provider.windows = [
                RelayWindow(id: "session", kind: "session", title: "Session", used: spec.1, resetsAt: now.addingTimeInterval(spec.2)),
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: max(10, spec.1 - 15), resetsAt: now.addingTimeInterval(spec.2 + 9000 + Double(index) * 600)),
            ]
            entry.provider.primaryWindowID = "session"
            return entry
        }
        let cache = ReadingCache(savedAt: now, isSample: false, items: items)
        let arrangement = WidgetArrangement(order: .urgency, sequence: [], hidden: [Provider.antigravity.rawValue])
        let horizon = now.addingTimeInterval(8 * 3600)
        let rows = UsageWidgetView.rows(in: .systemMedium)
        let result = WidgetRefreshResult(cache: cache)

        var unmemoizedCalls = 0
        func unmemoizedMake(date: Date, style: WidgetStyleOption = .recommended) -> ReadingsEntry {
            unmemoizedCalls += 1
            return ReadingsEntry.make(cache, choice: .automatic, arrangement: arrangement, style: style, date: date)
        }
        let oldBoundaries = cache.boundaryEntries(after: now, until: horizon) { date in
            Set(unmemoizedMake(date: date).items.prefix(rows).map(\.id))
        }
        let oldKept = [now] + oldBoundaries
        let oldWording = ReadingCache.countdownEntries(at: oldKept, until: horizon) { date in
            Array(unmemoizedMake(date: date).items.prefix(rows))
        }
        let oldDates = Array(Set(oldKept + oldWording)).sorted()
        let oldEntries = oldDates.map { unmemoizedMake(date: $0, style: .tiles) }
        unmemoizedCalls += 1
        let oldNextReload = result.nextReload(after: now, reloads: 4)

        var memoizedCalls = 0
        let built = ReadingsEntry.timeline(
            cache,
            choice: .automatic,
            arrangement: arrangement,
            style: .tiles,
            rows: rows,
            now: now,
            horizon: horizon
        ) { source, date in
            memoizedCalls += 1
            return source.presented(at: date)
        }
        let newNextReload = result.nextReload(after: now, reloads: 4, presentedItems: built.presentedAtNow)

        XCTAssertEqual(built.entries.map(\.date), oldEntries.map(\.date))
        XCTAssertEqual(built.entries.map(\.items), oldEntries.map(\.items))
        XCTAssertEqual(built.entries.map(\.checkedAt), oldEntries.map(\.checkedAt))
        XCTAssertEqual(built.entries.map(\.allHidden), oldEntries.map(\.allHidden))
        XCTAssertEqual(built.entries.map(\.style), oldEntries.map(\.style))
        XCTAssertEqual(newNextReload, oldNextReload)
        XCTAssertEqual(memoizedCalls, built.entries.count)
        XCTAssertGreaterThan(built.entries.count, 15)
        XCTAssertGreaterThan(unmemoizedCalls, memoizedCalls + oldKept.count)
    }

    func testNonChartWidgetsSkipHistoryFetchWhileCarryingSavedHistoryForLargeWidgets() {
        XCTAssertTrue(UsageWidgetView.drawsHistory(in: .systemLarge, style: .recommended))
        XCTAssertTrue(UsageWidgetView.drawsHistory(in: .systemLarge, style: .list))
        XCTAssertTrue(UsageWidgetView.drawsHistory(in: .systemLarge, style: .tiles))
        XCTAssertTrue(UsageWidgetView.drawsHistory(in: .systemMedium, style: .tiles))
        XCTAssertFalse(UsageWidgetView.drawsHistory(in: .systemMedium, style: .recommended))
        XCTAssertFalse(UsageWidgetView.drawsHistory(in: .systemMedium, style: .list))
        XCTAssertFalse(UsageWidgetView.drawsHistory(in: .systemSmall, style: .recommended))
        XCTAssertFalse(UsageWidgetView.drawsHistory(in: .systemSmall, style: .tiles))
        XCTAssertFalse(UsageWidgetView.drawsHistory(in: .accessoryCircular, style: .recommended))
        XCTAssertFalse(UsageWidgetView.drawsHistory(in: .accessoryRectangular, style: .recommended))
        XCTAssertFalse(UsageWidgetView.drawsHistory(in: .accessoryInline, style: .recommended))

        var week = UsageHistory(endingAt: now)
        week.record(30, at: now.addingTimeInterval(-7200))
        week.record(42, at: now.addingTimeInterval(-3600))
        var macItem = item(.claude, origin: .mac, source: "Mac")
        macItem.sourceID = "src-mac"
        macItem.history = ["weekly": week]
        let previous = ReadingCache(savedAt: now.addingTimeInterval(-900), isSample: false, items: [macItem])

        var updatedProvider = macItem.provider
        updatedProvider.checkedAt = now
        updatedProvider.fetchedAt = now
        updatedProvider.windows[0].used = 58
        let activeMac = RelayMerge.Source(
            id: "src-mac",
            label: "Mac",
            envelope: RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: now, providers: [updatedProvider]),
            kind: .mac
        )

        let carried = WidgetRefresher.resolvedHistories(
            fetched: [:],
            sources: [activeMac],
            previous: previous,
            includeHistory: false,
            signedOut: false
        )
        let assembled = ReadingAssembler.assemble(sources: [activeMac], histories: carried, now: now)
        XCTAssertEqual(assembled.connected.first?.provider.windows.first?.used, 58)
        XCTAssertEqual(assembled.connected.first?.history["weekly"], week)

        let afterRemoval = WidgetRefresher.resolvedHistories(
            fetched: [:],
            sources: [],
            previous: previous,
            includeHistory: false,
            signedOut: false
        )
        XCTAssertTrue(afterRemoval.isEmpty)

        let afterSignOut = WidgetRefresher.resolvedHistories(
            fetched: [:],
            sources: [activeMac],
            previous: previous,
            includeHistory: false,
            signedOut: true
        )
        XCTAssertTrue(afterSignOut.isEmpty)

        var freshWeek = UsageHistory(endingAt: now)
        freshWeek.record(58, at: now)
        let freshFetched = ["src-mac": RelayHistory(series: [RelayHistory.key(provider: "claude", window: "weekly"): freshWeek])]
        let replaced = WidgetRefresher.resolvedHistories(
            fetched: freshFetched,
            sources: [activeMac],
            previous: previous,
            includeHistory: true,
            signedOut: false
        )
        XCTAssertEqual(replaced, freshFetched)
    }

    func testChartWidgetDoesNotTrustOrJoinNonHistoryWidgetRefresh() async throws {
        let coalescer = WidgetRefresher.RefreshCoalescer()
        let now = self.now
        let smallMarker = ReadingCache(savedAt: now, isSample: false, items: [])
        let largeMarker = ReadingCache(savedAt: now.addingTimeInterval(60), isSample: false, items: [])
        let smallStarted = Mutex(false)
        let siblingEntered = Mutex(false)
        let trailingEntered = Mutex(false)
        let smallCount = Mutex(0)
        let largeCount = Mutex(0)
        let smallRelease = AsyncStream<Void>.makeStream()
        let largeRelease = AsyncStream<Void>.makeStream()

        let smallTask = Task.detached { @Sendable in
            await coalescer.run(includeHistory: false) {
                smallCount.withLock { $0 += 1 }
                smallStarted.withLock { $0 = true }
                for await _ in smallRelease.stream { break }
                return WidgetRefreshResult(cache: smallMarker)
            }
        }
        while !smallStarted.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let siblingSmallTask = Task.detached { @Sendable in
            siblingEntered.withLock { $0 = true }
            return await coalescer.run(includeHistory: false) {
                smallCount.withLock { $0 += 1 }
                return WidgetRefreshResult(cache: nil)
            }
        }
        while !siblingEntered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(25))

        let largeTask = Task.detached { @Sendable in
            await coalescer.run(includeHistory: true) {
                largeCount.withLock { $0 += 1 }
                for await _ in largeRelease.stream { break }
                return WidgetRefreshResult(cache: largeMarker)
            }
        }
        while largeCount.withLock({ $0 }) == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let trailingSmallTask = Task.detached { @Sendable in
            trailingEntered.withLock { $0 = true }
            return await coalescer.run(includeHistory: false) {
                smallCount.withLock { $0 += 1 }
                return WidgetRefreshResult(cache: nil)
            }
        }
        while !trailingEntered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(25))

        smallRelease.continuation.yield()
        smallRelease.continuation.finish()
        largeRelease.continuation.yield()
        largeRelease.continuation.finish()
        let (smallResult, siblingResult, largeResult, trailingResult) = await (
            smallTask.value,
            siblingSmallTask.value,
            largeTask.value,
            trailingSmallTask.value
        )
        XCTAssertEqual(smallCount.withLock { $0 }, 1)
        XCTAssertEqual(largeCount.withLock { $0 }, 1)
        XCTAssertEqual(smallResult.cache?.savedAt, smallMarker.savedAt)
        XCTAssertEqual(siblingResult.cache?.savedAt, smallMarker.savedAt)
        XCTAssertEqual(largeResult.cache?.savedAt, largeMarker.savedAt)
        XCTAssertEqual(trailingResult.cache?.savedAt, largeMarker.savedAt)

        let macItem = item(.claude, origin: .mac)
        let envelope = RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: now, providers: [macItem.provider])
        let source = RelayMerge.Source(id: "src-mac", label: "Mac", envelope: envelope, kind: .mac)
        var previous = ReadingCache(savedAt: now.addingTimeInterval(-300), isSample: false, items: [macItem])
        previous.relaySnapshot = .init(checkedAt: now.addingTimeInterval(-300), sources: [.init(source)])
        let cloudSource = CloudRelay.Source(id: "src-mac", kind: "mac", label: "Mac", modifiedAt: now, envelope: envelope, needsNewerApp: false)

        let noHistoryRead = await WidgetRefresher.readRelay(
            previous: previous,
            now: now,
            includeHistory: false,
            accountStatus: { .available },
            contents: { _ in CloudRelay.Contents(sources: [cloudSource], histories: [:]) },
            sources: { _ in CloudRelay.SourceRead(sources: [cloudSource], missing: []) },
            clock: { now }
        )
        XCTAssertTrue(noHistoryRead.isComplete)
        XCTAssertFalse(noHistoryRead.fetchedHistory)

        let historyRead = await WidgetRefresher.readRelay(
            previous: previous,
            now: now,
            includeHistory: true,
            accountStatus: { .available },
            contents: { _ in CloudRelay.Contents(sources: [cloudSource], histories: [:]) },
            sources: { _ in CloudRelay.SourceRead(sources: [cloudSource], missing: []) },
            clock: { now }
        )
        XCTAssertTrue(historyRead.isComplete)
        XCTAssertTrue(historyRead.fetchedHistory)

        let fallbackRead = await WidgetRefresher.readRelay(
            previous: previous,
            now: now,
            includeHistory: true,
            budget: 0.3,
            completeShare: 0.05,
            hedgeDelay: 0.01,
            accountStatus: { .available },
            contents: { _ in
                try await Task.sleep(for: .seconds(5))
                return CloudRelay.Contents(sources: [], histories: [:])
            },
            sources: { _ in CloudRelay.SourceRead(sources: [cloudSource], missing: []) },
            clock: { now }
        )
        XCTAssertTrue(fallbackRead.isComplete)
        XCTAssertFalse(fallbackRead.fetchedHistory)
    }

    func testOverlappingSmallAndChartReadsShareOnlyAccountStatus() async {
        actor RelayCalls {
            private(set) var counts = (status: 0, contents: 0, sources: 0)

            func recordStatus() { counts.status += 1 }
            func recordContents() { counts.contents += 1 }
            func recordSources() { counts.sources += 1 }
        }

        let now = self.now
        let mac = item(.claude, origin: .mac)
        let envelope = RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: now, providers: [mac.provider])
        let source = RelayMerge.Source(id: "src-mac", label: "Mac", envelope: envelope, kind: .mac)
        let stale = now.addingTimeInterval(-1800)
        var cache = ReadingCache(savedAt: stale, isSample: false, items: [mac])
        cache.relaySnapshot = .init(checkedAt: stale, sources: [.init(source)])
        let previous = cache
        let started = AsyncStream<Void>.makeStream()
        let calls = RelayCalls()
        @Sendable func read(history: Bool) async -> WidgetRefresher.RelayResult {
            await WidgetRefresher.readRelay(
                previous: previous, now: now, includeHistory: history,
                accountStatus: {
                    await calls.recordStatus()
                    started.continuation.finish()
                    try await Task.sleep(for: .milliseconds(150))
                    return .available
                },
                contents: { _ in
                    await calls.recordContents()
                    throw CKError(.networkFailure)
                },
                sources: { names in
                    await calls.recordSources()
                    try await Task.sleep(for: .milliseconds(150))
                    return CloudRelay.SourceRead(sources: [], missing: Set(names))
                }
            )
        }
        let small = Task { await read(history: false) }
        for await _ in started.stream {}
        let chart = await read(history: true)
        let first = await small.value
        for result in [first, chart] {
            XCTAssertTrue(result.isComplete)
            XCTAssertEqual(result.removed?["src-mac"], now)
            XCTAssertFalse(result.fetchedHistory)
        }
        let counts = await calls.counts
        XCTAssertEqual(counts.status, 1)
        XCTAssertEqual(counts.contents, 2)
        XCTAssertEqual(counts.sources, 2)
    }

    func testEarlierWidgetRemovalCannotEraseAnInterveningSourceConfirmation() async throws {
        try await checkInterveningConfirmation(live: false)
    }

    func testTimedOutWidgetLookupCannotEraseAnInterveningLiveReading() async throws {
        try await checkInterveningConfirmation(live: true)
    }

    private func checkInterveningConfirmation(live: Bool) async throws {
        let mac = item(.claude, origin: .mac)
        let envelope = RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: now, providers: [mac.provider])
        let source = RelayMerge.Source(id: "src-mac", label: "Mac", envelope: envelope, kind: .mac)
        let staleAt = now.addingTimeInterval(-1800)
        let smallAt = now
        let confirmedAt = now.addingTimeInterval(1)
        let chartAt = now.addingTimeInterval(2)
        var stale = ReadingCache(savedAt: staleAt, isSample: false, items: [mac])
        stale.relaySnapshot = .init(checkedAt: staleAt, sources: [.init(source)])
        stale.cloudReadAt = staleAt
        var updated = mac
        updated.provider.checkedAt = confirmedAt
        updated.provider.windows[0].used = 91
        let fresh = RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: confirmedAt, providers: [updated.provider])
        let latest = RelayMerge.Source(id: source.id, label: source.label, envelope: fresh, kind: .mac)
        var confirmed = ReadingCache(savedAt: confirmedAt, isSample: false, items: [updated])
        confirmed.relaySnapshot = .init(checkedAt: live ? staleAt : confirmedAt, sources: [.init(latest)])
        confirmed.cloudReadAt = live ? staleAt : confirmedAt
        for chartCache in [confirmed, stale] {
            let started = AsyncStream<Void>.makeStream()
            async let small = WidgetRefresher.readRelay(
                previous: stale, now: smallAt, includeHistory: false, budget: live ? 0.25 : 2,
                accountStatus: { .available },
                contents: { _ in throw CKError(.networkFailure) },
                sources: { names in
                    started.continuation.finish()
                    try await Task.sleep(for: .milliseconds(live ? 500 : 200))
                    return CloudRelay.SourceRead(sources: [], missing: Set(names))
                }
            )
            for await _ in started.stream {}
            let chart = await WidgetRefresher.readRelay(
                previous: chartCache, now: chartAt, includeHistory: true,
                accountStatus: { .available },
                contents: { _ in throw CKError(.networkFailure) },
                sources: { _ in
                    let found = CloudRelay.Source(id: source.id, kind: "mac", label: source.label, modifiedAt: confirmedAt,
                                                  envelope: fresh, needsNewerApp: false)
                    return CloudRelay.SourceRead(sources: [found], missing: [])
                }
            )
            let first = await small
            if live {
                XCTAssertNil(first.contents)
                XCTAssertNotNil(first.retryAt)
            } else {
                XCTAssertEqual(first.removed?[source.id], smallAt)
            }
            let contents = try XCTUnwrap(chart.contents)
            XCTAssertNil(chart.removed?[source.id])
            XCTAssertEqual(contents.sources.first?.envelope, fresh)
            var incoming = ReadingCache(savedAt: chartAt, isSample: false, items: [])
            incoming.cloudReadAt = chart.cloudReadAt(previous: chartCache.cloudReadAt, now: chartAt)
            XCTAssertEqual(incoming.cloudReadAt, chartAt)
            incoming.relaySnapshot = .init(checkedAt: try XCTUnwrap(chart.membershipAt), sources: contents.sources.compactMap { found in
                found.envelope.map { ReadingCache.SourceSnapshot(.init(id: found.id, label: found.label, envelope: $0, kind: .mac)) }
            }, removed: chart.removed)
            let merged = confirmed.mergingUpdate(incoming, now: chartAt)
            XCTAssertEqual(merged.cloudReadAt, chartAt)
            XCTAssertEqual(merged.relaySnapshot?.sources.map(\.id), [source.id])
            XCTAssertEqual(merged.items.first?.id, mac.id)
            XCTAssertEqual(merged.items.first?.provider.windows.first?.used, 91)
        }
    }

    func testWidgetAccountChecksSeparateGenerationsAndCancelUnusedWork() async throws {
        let checks = WidgetRefresher.AccountChecks()
        let started = AsyncStream<Void>.makeStream()
        let cancelled = AsyncStream<Void>.makeStream()
        let blocked = Task {
            try await checks.run(generation: nil) {
                started.continuation.finish()
                try await withTaskCancellationHandler {
                    try await Task.sleep(for: .seconds(5))
                } onCancel: {
                    cancelled.continuation.finish()
                }
                return .available
            }
        }
        for await _ in started.stream {}
        let changedAccount = try await checks.run(generation: "next") { .noAccount }
        XCTAssertEqual(changedAccount, .noAccount)
        blocked.cancel()
        guard case .failure(let error) = await blocked.result, error is CancellationError else {
            return XCTFail("Cancelled widget received a result")
        }
        for await _ in cancelled.stream {}
        let retry = try await checks.run(generation: nil) { .restricted }
        let later = try await checks.run(generation: nil) { .available }
        XCTAssertEqual(retry, .restricted)
        XCTAssertEqual(later, .available)
    }

    func testSmallWidgetTimeoutDoesNotCancelChartAccountCheckOrHistory() async {
        let now = self.now
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        async let small = WidgetRefresher.readRelay(
            previous: nil, now: now, includeHistory: false, budget: 0.3,
            accountStatus: {
                started.continuation.finish()
                for await _ in release.stream {}
                try Task.checkCancellation()
                return .available
            },
            contents: { _ in throw CKError(.networkFailure) },
            sources: { _ in throw CKError(.networkFailure) }
        )
        for await _ in started.stream {}
        async let chart = WidgetRefresher.readRelay(
            previous: nil, now: now, includeHistory: true,
            accountStatus: {
                XCTFail("Chart started another account check")
                return .available
            },
            contents: { _ in CloudRelay.Contents(sources: [], histories: ["mac": RelayHistory(series: [:])]) },
            sources: { _ in throw CKError(.networkFailure) }
        )
        let timedOut = await small
        release.continuation.finish()
        let result = await chart
        XCTAssertNotNil(timedOut.retryAt)
        XCTAssertTrue(result.fetchedHistory)
        XCTAssertNotNil(result.contents?.histories["mac"])
    }

    func testWidgetRefresherPreservesHedgedAnswerWhenAccountCheckLeavesSmallBudget() async {
        let now = self.now
        var macItem = item(.claude, origin: .mac)
        macItem.provider.windows[0].used = 40
        let oldEnvelope = RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: now.addingTimeInterval(-300), providers: [macItem.provider])
        let oldSource = RelayMerge.Source(id: "src-mac", label: "Mac", envelope: oldEnvelope, kind: .mac)
        var previous = ReadingCache(savedAt: now.addingTimeInterval(-300), isSample: false, items: [macItem])
        previous.relaySnapshot = .init(checkedAt: now.addingTimeInterval(-300), sources: [.init(oldSource)])

        var freshItem = macItem
        freshItem.provider.windows[0].used = 91
        let freshEnvelope = RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: now, providers: [freshItem.provider])
        let freshCloudSource = CloudRelay.Source(id: "src-mac", kind: "mac", label: "Mac", modifiedAt: now, envelope: freshEnvelope, needsNewerApp: false)

        let start = Date()
        let result = await WidgetRefresher.readRelay(
            previous: previous,
            now: now,
            includeHistory: false,
            budget: 0.45,
            completeShare: 0.4,
            hedgeDelay: 0.03,
            accountStatus: {
                try await Task.sleep(for: .milliseconds(120))
                return .available
            },
            contents: { _ in
                try await Task.sleep(for: .seconds(5))
                return CloudRelay.Contents(sources: [], histories: [:])
            },
            sources: { _ in
                CloudRelay.SourceRead(sources: [freshCloudSource], missing: [])
            },
            clock: { Date() }
        )
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.9)
        XCTAssertEqual(result.contents?.sources.first?.envelope?.providers.first?.windows.first?.used, 91)
        XCTAssertTrue(result.isComplete)
    }
}
