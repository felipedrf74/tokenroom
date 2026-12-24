import Foundation

enum WidgetReloadSchedule {
    static let defaultsKey = "widgetReloadBaseline"
    static let checkStep: TimeInterval = 45 * 60
    static let changeSpacing: TimeInterval = 10 * 60
    static let changeAllowance = 24

    struct Baseline: Codable {
        var requestedAt: Date
        var isSample: Bool
        var accountGeneration: String?
        var providers: [RelayProvider]

        init(cache: ReadingCache, at now: Date) {
            requestedAt = now
            isSample = cache.isSample
            accountGeneration = cache.accountGeneration
            providers = cache.items.map(\.provider)
        }

        var cache: ReadingCache {
            ReadingCache(savedAt: requestedAt, isSample: isSample,
                         items: providers.map { .init(provider: $0, source: "") },
                         accountGeneration: accountGeneration)
        }
    }

    static func load(from defaults: UserDefaults) -> Baseline? {
        defaults.data(forKey: defaultsKey).flatMap { try? RelayEnvelope.decoder.decode(Baseline.self, from: $0) }
    }

    static func record(_ cache: ReadingCache, at now: Date, in defaults: UserDefaults) {
        guard let data = try? RelayEnvelope.encoder.encode(Baseline(cache: cache, at: now)) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    static func needsReload(_ cache: ReadingCache, since baseline: Baseline?, at now: Date,
                            background: Bool, reloads: Int) -> Bool {
        guard let baseline, baseline.accountGeneration == cache.accountGeneration else { return true }
        let previous = baseline.cache
        if background {
            if cache.reloadSignature(at: now) != previous.reloadSignature(at: now) { return true }
            if reloads < changeAllowance,
               now.timeIntervalSince(baseline.requestedAt) >= changeSpacing || now < baseline.requestedAt,
               cache.materialHash(at: now) != previous.materialHash(at: now) { return true }
        } else if cache.materialHash(at: now) != previous.materialHash(at: now) {
            return true
        }
        let previousChecks = WatchHandoffSchedule.checks(in: previous)
        let step = background ? checkStep : 0
        let advanced = cache.presented(at: now).items.contains { item in
            guard item.provider.isLive, let checked = item.provider.checkedAt ?? item.provider.fetchedAt,
                  let old = previousChecks[item.id] else { return false }
            let oldCheck = min(old, baseline.requestedAt)
            let moved = min(checked, now).timeIntervalSince(oldCheck)
            return moved > 0 && moved >= step
        }
        return advanced && (!background || reloads < WidgetSchedule.busyAllowance)
    }
}

enum WatchComplicationReloadSchedule {
    static let defaultsKey = "watchComplicationReloadBaseline"

    static func scope(for cutoff: Date?) -> String? {
        cutoff.map { String($0.timeIntervalSinceReferenceDate.bitPattern) }
    }

    static func load(from defaults: UserDefaults) -> WidgetReloadSchedule.Baseline? {
        defaults.data(forKey: defaultsKey).flatMap { try? RelayEnvelope.decoder.decode(WidgetReloadSchedule.Baseline.self, from: $0) }
    }

    static func record(_ cache: ReadingCache, cutoff: Date?, at now: Date, in defaults: UserDefaults) {
        var scoped = cache
        scoped.accountGeneration = scope(for: cutoff)
        guard let data = try? RelayEnvelope.encoder.encode(WidgetReloadSchedule.Baseline(cache: scoped, at: now)) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    static func clear(in defaults: UserDefaults) {
        defaults.removeObject(forKey: defaultsKey)
    }

    static func needsReload(
        _ cache: ReadingCache,
        cutoff: Date?,
        since baseline: WidgetReloadSchedule.Baseline?,
        at now: Date,
        background: Bool,
        reloadWhenShown: Bool = false,
        reloads: Int
    ) -> Bool {
        var scoped = cache
        scoped.accountGeneration = scope(for: cutoff)
        if WidgetReloadSchedule.needsReload(scoped, since: baseline, at: now, background: background, reloads: reloads) {
            return true
        }
        guard reloadWhenShown, let baseline else { return false }
        return scoped.materialHash(at: now) != baseline.cache.materialHash(at: now)
    }
}

struct WidgetRefreshResult: Sendable {
    static let retryAllowance = 16
    var cache: ReadingCache?
    var retryAt: Date? = nil

    static func retryDate(cloudRetryAt: Date?, keyFailures: [ProviderError], now: Date) -> Date? {
        cloudRetryAt ?? (keyFailures.contains(.unreachable) ? now : nil)
    }

    func nextReload(after now: Date, reloads: Int, presentedItems: [ReadingCache.Item]? = nil) -> Date {
        if let retryAt {
            let interval = reloads < Self.retryAllowance ? 5 * 60.0 : WidgetSchedule.calmInterval
            return max(now.addingTimeInterval(interval), retryAt)
        }
        if let presentedItems {
            return WidgetSchedule.nextReload(after: now, items: presentedItems, reloads: reloads)
        }
        return cache?.nextReload(after: now, reloads: reloads)
            ?? WidgetSchedule.nextReload(after: now, items: [], reloads: reloads)
    }
}
