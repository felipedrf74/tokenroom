import ActivityKit
import AppIntents
import Foundation

struct SessionActivityAttributes: ActivityAttributes {
    typealias ContentState = SessionActivityState

    var providerID: String
    var providerName: String
    var shortName: String
    var monogram: String
    var tint: String
    var windowID: String
    var windowTitle: String
    var windowSeconds: Double? = nil

    var usageRoute: String {
        providerID == Provider.grok.rawValue && windowID == "on-demand" ? XSubscription.extraRoute : providerID
    }
}

enum LiveActivities {
    static let lingering: TimeInterval = 15 * 60

    static func candidate(in provider: RelayProvider, preferring window: String? = nil, now: Date = .now) -> RelayWindow? {
        provider.windowToFollow(preferring: window, now: now)
    }

    static var isEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    private static var shown: [Activity<SessionActivityAttributes>] {
        Activity<SessionActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    static func matches(_ attributes: SessionActivityAttributes, provider: RelayProvider, window: RelayWindow, replacing: Bool = false) -> Bool {
        if replacing && !provider.followsLimitsSideBySide {
            return attributes.providerID == provider.id
        }
        return provider.linkedWindow(providerID: attributes.providerID, windowID: attributes.windowID, title: attributes.windowTitle)?.id == window.id
    }

    static func isFollowing(_ attributes: SessionActivityAttributes, activityState: ActivityState, content: SessionActivityState,
                            provider: RelayProvider, window: RelayWindow, now: Date) -> Bool {
        guard activityState == .active, !content.shown(isStale: false, now: now).isStale,
              matches(attributes, provider: provider, window: window),
              let reset = window.resetsAt, reset > now else { return false }
        return isSamePeriod(content, window: window, reset: reset)
    }

    private static func isSamePeriod(_ old: SessionActivityState, window: RelayWindow, reset: Date) -> Bool {
        AlertRules.isSameInstance(old.resetsAt, reset)
            || AlertRules.isSmallMove(from: old.resetsAt, to: reset, usedBefore: old.used, usedNow: window.used,
                                      length: window.periodSec ?? AlertRules.typicalLength(kind: window.kind))
    }

    static func keeps(_ attributes: SessionActivityAttributes, activityState: ActivityState, content: SessionActivityState,
                      provider: RelayProvider, now: Date) -> Bool {
        provider.windows.contains {
            isFollowing(attributes, activityState: activityState, content: content, provider: provider, window: $0, now: now)
        }
    }

    static func followedWindow(_ attributes: SessionActivityAttributes, activityState: ActivityState = .active, content: SessionActivityState,
                               provider: RelayProvider, now: Date) -> RelayWindow? {
        guard content.shown(isStale: activityState == .stale, now: now).awaitingReading != true,
              let window = provider.linkedWindow(providerID: attributes.providerID, windowID: attributes.windowID, title: attributes.windowTitle) else { return nil }
        if let reset = window.resetsAt, !isSamePeriod(content, window: window, reset: reset) { return nil }
        return window
    }

    static func followed(in provider: RelayProvider, now: Date = .now) -> Set<String> {
        Set(shown.compactMap { followedWindow($0.attributes, activityState: $0.activityState, content: $0.content.state, provider: provider, now: now)?.id })
    }

    static func activity(for provider: RelayProvider, window: RelayWindow, now: Date = .now) -> Activity<SessionActivityAttributes>? {
        shown.first { isFollowing($0.attributes, activityState: $0.activityState, content: $0.content.state,
                                  provider: provider, window: window, now: now) }
    }

    @MainActor
    @discardableResult
    static func start(_ provider: RelayProvider, window: RelayWindow, pace: Pace?, now: Date = .now) async throws -> Bool {
        guard isEnabled, let resetsAt = window.resetsAt, resetsAt > now else { return false }
        if activity(for: provider, window: window, now: now) != nil { return true }
        await stop(provider, window: window, replacing: true)
        if activity(for: provider, window: window, now: now) != nil { return true }
        guard !shown.contains(where: { matches($0.attributes, provider: provider, window: window, replacing: true) }) else { return false }
        let attributes = SessionActivityAttributes(
            providerID: provider.id,
            providerName: provider.name,
            shortName: provider.shortName,
            monogram: provider.monogram,
            tint: provider.tint,
            windowID: window.id,
            windowTitle: window.displayTitle,
            windowSeconds: window.periodSec ?? AlertRules.typicalLength(kind: window.kind)
        )
        let checkedAt = provider.effectiveCheckedAt(for: window)
        let state = SessionActivityAttributes.ContentState(used: window.used, resetsAt: resetsAt, isStale: !provider.isLive || provider.isIndividuallyStale(window, now: now), checkedAt: checkedAt,
                                                           paceTone: provider.paceTone(for: window, pace: pace, now: now))
        let staleDate = LiveActivityFreshness.staleDate(resetsAt: resetsAt, checkedAt: checkedAt)
        _ = try Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: staleDate, relevanceScore: window.used), pushType: nil)
        return true
    }

    static func startMostUrgent(now: Date = .now) async throws -> Bool {
        guard let next = savedReadings?.mostUrgentToFollow(at: now) else { return false }
        if !next.provider.followsLimitsSideBySide, shown.contains(where: {
            keeps($0.attributes, activityState: $0.activityState, content: $0.content.state, provider: next.provider, now: now)
        }) { return true }
        return try await start(next.provider, window: next.window, pace: next.pace, now: now)
    }

    static var savedReadings: ReadingCache? {
        if AppGroup.defaults.bool(forKey: "sampleMode") { return SampleData.cache() }
        return PhoneCacheAccess.load(at: ReadingCache.defaultURL, defaults: AppGroup.defaults)
    }

    static let offMessage = "Live Activities are off for Tokenroom. Turn them on in the iPhone's Settings app, under Apps › Tokenroom."

    static let sampleDataMessage = "Couldn't follow sample data. Turn off sample data in Settings to follow your own usage."

    static func readingSamples(_ items: [ReadingCache.Item]) -> [String: [String: [(date: Date, used: Double)]]] {
        items.reduce(into: [:]) { samples, item in
            samples[item.provider.id] = item.history.mapValues(\.points)
        }
    }

    static func removedCodexSession(in providers: [RelayProvider], since checkedAt: Date?, now: Date) -> Bool {
        guard let reading = newerReading(of: Provider.openai.rawValue, in: providers, since: checkedAt, now: now) else { return false }
        return !reading.windows.contains { $0.id == "session" }
    }

    static func lostRenamedLimit(_ attributes: SessionActivityAttributes, in providers: [RelayProvider], since checkedAt: Date?, now: Date) -> Bool {
        guard WindowIdentity.isLegacyPositional(provider: attributes.providerID, windowID: attributes.windowID),
              let reading = newerReading(of: attributes.providerID, in: providers, since: checkedAt, now: now) else { return false }
        return reading.linkedWindow(providerID: attributes.providerID, windowID: attributes.windowID, title: attributes.windowTitle) == nil
    }

    private static func newerReading(of id: String, in providers: [RelayProvider], since checkedAt: Date?, now: Date) -> RelayProvider? {
        guard let reading = providers.first(where: { $0.id == id }),
              reading.isLive, let fetched = reading.fetchedAt ?? reading.checkedAt,
              fetched >= (checkedAt ?? .distantPast), !ReadingFreshness.isStale(fetched, now: now),
              !reading.windows.isEmpty else { return nil }
        return reading
    }

    static func update(with providers: [RelayProvider], preferences: AlertPreferences, samples: [String: [String: [(date: Date, used: Double)]]] = [:], now: Date = .now) async {
        for activity in shown {
            let old = activity.content.state
            let followed = activity.attributes
            let provider = providers.reading(for: followed.providerID, windowID: followed.windowID, title: followed.windowTitle, provider: \.self)
            let window = provider?.linkedWindow(providerID: followed.providerID, windowID: followed.windowID, title: followed.windowTitle)
            guard let provider, let window, let resetsAt = window.resetsAt, resetsAt > now,
                  isSamePeriod(old, window: window, reset: resetsAt)
            else {
                if followed.providerID == Provider.openai.rawValue, followed.windowID == "session",
                   removedCodexSession(in: providers, since: old.checkedAt, now: now) {
                    await activity.end(nil, dismissalPolicy: .immediate)
                } else if lostRenamedLimit(followed, in: providers, since: old.checkedAt, now: now) {
                    await activity.end(nil, dismissalPolicy: .immediate)
                } else if old.resetsAt <= now || window?.resetsAt != nil {
                    await end(activity, resetAt: old.resetsAt, now: now)
                }
                continue
            }
            let checkedAt = provider.effectiveCheckedAt(for: window)
            let pace = UsageRanking.pace(for: provider.timedQuota(window), isStale: !provider.isLive,
                                         samples: samples[provider.id]?[window.id] ?? [], now: now)
            var state = SessionActivityAttributes.ContentState(used: window.used, resetsAt: resetsAt, isStale: !provider.isLive || provider.isIndividuallyStale(window, now: now),
                                                               warnedRunsOut: old.warnedRunsOut, checkedAt: checkedAt,
                                                               paceTone: provider.paceTone(for: window, pace: pace, now: now))
            let alert = pendingAlert(from: old, to: &state, provider: provider, window: window, preferences: preferences,
                                     samples: samples[provider.id]?[window.id] ?? [], now: now)
            guard alert != nil || LiveActivityFreshness.needsUpdate(from: old, to: state, now: now) else { continue }
            let staleDate = LiveActivityFreshness.staleDate(resetsAt: resetsAt, checkedAt: checkedAt)
            await activity.update(ActivityContent(state: state, staleDate: staleDate, relevanceScore: window.used), alertConfiguration: alert)
        }
    }

    static func pendingAlert(from old: SessionActivityState, to state: inout SessionActivityState, provider: RelayProvider,
                             window: RelayWindow, preferences: AlertPreferences, samples: [(date: Date, used: Double)], now: Date) -> AlertConfiguration? {
        let resetsAt = state.resetsAt
        let crossed = (!state.isStale && old.awaitingReading != true ? [95, 80] : []).first { level in
            preferences.thresholds(for: window).contains(level) && old.used < Double(level) && window.used >= Double(level)
                && (level >= 95 || !preferences.isQuiet(at: now))
        }
        var alert = crossed.map { level in
            AlertConfiguration(
                title: "\(provider.name): \(level)% used",
                body: "\(window.displayTitle) \(RelativeTime.resets(resetsAt, now: now) ?? "resets soon").",
                sound: .default
            )
        }
        if alert == nil, old.warnedRunsOut != true,
           let runsOut = AlertRules.runsOut(provider, window: window, preferences: preferences, samples: samples, now: now),
           runsOut.isUrgent || !preferences.isQuiet(at: now) {
            alert = AlertConfiguration(title: "\(runsOut.title)", body: "\(runsOut.body)", sound: .default)
            state.warnedRunsOut = true
        }
        return alert
    }

    private static func end(_ activity: Activity<SessionActivityAttributes>, resetAt: Date, now: Date) async {
        var final = activity.content.state
        final.resetsAt = resetAt
        final.isStale = true
        final.awaitingReading = true
        await activity.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .after(now.addingTimeInterval(lingering)))
    }

    static func stop(_ provider: RelayProvider, window: RelayWindow, replacing: Bool = false) async {
        for activity in Activity<SessionActivityAttributes>.activities where activity.activityState != .dismissed {
            guard matches(activity.attributes, provider: provider, window: window, replacing: replacing) else { continue }
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}

struct FollowUsageIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Follow Usage on Lock Screen"
    static let description = IntentDescription("Shows your most urgent limit that resets within 8 hours on the Lock Screen and in the Dynamic Island, until it resets.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard LiveActivities.isEnabled else {
            return .result(dialog: "\(LiveActivities.offMessage)")
        }
        if LiveActivities.savedReadings?.isSample == true {
            return .result(dialog: "\(LiveActivities.sampleDataMessage)")
        }
        let started = try await LiveActivities.startMostUrgent()
        return .result(dialog: started ? "Following it until it resets." : "Nothing to follow: no 5-hour limit, or limit at 80% or more, resets within 8 hours.")
    }
}
