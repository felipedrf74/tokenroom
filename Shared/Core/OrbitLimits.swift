import Foundation

struct OrbitLimits {
    let limits: [PlanLimit]

    init(provider: RelayProvider, plan: UsageBoard.Plan, now: Date) {
        let known = [plan.summary.lead].compactMap { $0 } + plan.summary.others
        var available = provider.quotaWindows.filter { $0.isMetered && $0.used.isFinite && $0.used >= 0 }
        var ordered: [RelayWindow] = []
        func take(_ match: (RelayWindow) -> Bool) {
            if let index = available.firstIndex(where: match) {
                ordered.append(available.remove(at: index))
            }
        }
        switch Provider(rawValue: provider.id) {
        case .claude:
            take { $0.id == "weekly" }
            take { $0.id == "limit-fable" || $0.title.lowercased() == "fable weekly" }
            take { $0.windowKind == .session }
        case .antigravity:
            for id in ["gemini-weekly", "gemini-5h", "3p-weekly", "3p-5h"] {
                take { $0.id == id }
            }
        case .cursor:
            take { $0.id == "cursor-models" }
            take { $0.id == "other-models" }
        default:
            take { $0.windowKind == .weekly }
            take { $0.windowKind == .session }
        }
        limits = (ordered + available).map { window in
            known.first { $0.window == window }
                ?? PlanLimit(window, in: provider, pace: nil, isClose: false, now: now)
        }
    }

    static func title(_ window: RelayWindow) -> String {
        switch window.id {
        case "gemini-weekly": "Gemini week"
        case "gemini-5h": "Gemini 5h"
        case "3p-weekly": "Other week"
        case "3p-5h": "Other 5h"
        case "cursor-models": "Cursor"
        case "other-models": "Other"
        default: window.displayTitle.replacingOccurrences(of: "-hour", with: "h")
            .replacingOccurrences(of: " weekly", with: "")
        }
    }

    static func value(_ limit: PlanLimit, remaining: Bool) -> String {
        if limit.isAwaiting { return "—" }
        if remaining { return WeeklyPair.remainingPercent(used: limit.window.used) }
        return ReadingText.usedPercentText(limit.window) + "%"
    }

    static func lastReading(_ window: RelayWindow, provider: RelayProvider, now: Date) -> String {
        guard let checked = provider.effectiveCheckedAt(for: window), !ReadingFreshness.isFuture(checked, now: now) else { return "Last known" }
        return "Last read \(checked.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
    }

    static func runOut(_ limit: PlanLimit, now: Date) -> String? {
        guard limit.isCurrent, !limit.isReached, limit.blockedBy == nil, let pace = limit.pace,
              let end = pace.prominentRunOut(at: now), end > now else { return nil }
        return "Runs out \(Pace.shortMoment(end, now: now, timeZone: .current)) · resets \(Pace.shortMoment(pace.resetsAt, now: now, timeZone: .current))"
    }
}
