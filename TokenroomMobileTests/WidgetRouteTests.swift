import ActivityKit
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
        XCTAssertEqual(gemini.reachedName, "Other")
        XCTAssertEqual(gemini.balanceName, "Gemini 5h full")
        XCTAssertEqual(gemini.leftText, "62% left")
        plan.provider.windows[3].used = 100
        let both = try XCTUnwrap(RowReading(plan, date: now).pair)
        XCTAssertEqual(both.reachedName, "Other+5h")
        XCTAssertEqual(both.balanceName, "Gemini 5h full")
        XCTAssertTrue(both.weeklyDescription.contains("Gemini 5-hour limit reached"))
        XCTAssertTrue(both.weeklyDescription.contains("Other models 5-hour limit reached"))
        plan.provider.windows[0].used = 100
        plan.provider.windows[1].used = 2
        plan.provider.windows[2].used = 40
        let other = try XCTUnwrap(RowReading(plan, date: now).pair)
        XCTAssertEqual(other.reachedName, "Gemini")
        XCTAssertEqual(other.balanceName, "Other 5h full")
        XCTAssertEqual(other.leftText, "60% left")
        plan.provider.windows[3].resetsAt = now
        XCTAssertEqual(RowReading(plan, date: now).pair?.balanceName, "Other")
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
}
