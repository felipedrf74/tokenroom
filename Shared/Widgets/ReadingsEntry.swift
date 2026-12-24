import SwiftUI
import WidgetKit

struct ReadingsEntry: TimelineEntry {
    var date: Date
    var items: [ReadingCache.Item]
    var isSample: Bool
    var checkedAt: Date?
    var isPlaceholder = false
    var unavailableProvider: ProviderOption? = nil
    var allHidden = false
    var style: WidgetStyleOption = .recommended

    static func make(
        presented: ReadingCache?,
        choice: ProviderOption,
        arrangement: WidgetArrangement = WidgetArrangement(),
        style: WidgetStyleOption = .recommended,
        date: Date
    ) -> ReadingsEntry {
        let ranked = presented?.items ?? []
        var items = arrangement.arranged(ranked, id: \.id)
        if let id = choice.providerID {
            guard let pinned = ranked.reading(for: id, provider: \.provider) else {
                return ReadingsEntry(date: date, items: [], isSample: presented?.isSample ?? false,
                                     checkedAt: nil, unavailableProvider: choice, style: style)
            }
            items.removeAll { $0.id == pinned.id }
            items.insert(pinned, at: 0)
        }
        return ReadingsEntry(date: date, items: items, isSample: presented?.isSample ?? false,
                             checkedAt: items.compactMap { $0.provider.checkedAt ?? $0.provider.fetchedAt }.min(),
                             allHidden: items.isEmpty && !ranked.isEmpty, style: style)
    }

    static func make(_ cache: ReadingCache?, choice: ProviderOption, arrangement: WidgetArrangement = WidgetArrangement(), style: WidgetStyleOption = .recommended, date: Date) -> ReadingsEntry {
        make(presented: cache?.presented(at: date), choice: choice, arrangement: arrangement, style: style, date: date)
    }

    static func timeline(
        _ cache: ReadingCache?,
        choice: ProviderOption,
        arrangement: WidgetArrangement = WidgetArrangement(),
        style: WidgetStyleOption = .recommended,
        rows: Int,
        now: Date,
        horizon: Date,
        present: (ReadingCache, Date) -> ReadingCache = { $0.presented(at: $1) }
    ) -> (entries: [ReadingsEntry], presentedAtNow: [ReadingCache.Item]) {
        var memo: [Date: (presented: ReadingCache?, entry: ReadingsEntry)] = [:]
        func evaluated(at date: Date) -> (presented: ReadingCache?, entry: ReadingsEntry) {
            if let existing = memo[date] { return existing }
            let presented = cache.map { present($0, date) }
            let entry = make(presented: presented, choice: choice, arrangement: arrangement, style: style, date: date)
            let value = (presented, entry)
            memo[date] = value
            return value
        }
        let boundaries = cache?.boundaryEntries(after: now, until: horizon) { date in
            Set(evaluated(at: date).entry.items.prefix(rows).map(\.id))
        } ?? []
        let kept = [now] + boundaries
        let wording = ReadingCache.countdownEntries(at: kept, until: horizon) { date in
            Array(evaluated(at: date).entry.items.prefix(rows))
        }
        let dates = Array(Set(kept + wording)).sorted()
        let entries = dates.map { evaluated(at: $0).entry }
        let presentedAtNow = evaluated(at: now).presented?.items ?? []
        return (entries, presentedAtNow)
    }

    func checkedAt(first count: Int) -> Date? {
        items.prefix(count).compactMap { $0.provider.checkedAt ?? $0.provider.fetchedAt }.min()
    }

    func limitReached(beyond count: Int) -> ReadingCache.Item? {
        items.dropFirst(count).first { item in
            item.provider.isLive && item.provider.quotaWindows.contains {
                $0.isMetered && $0.used >= 100 && !$0.isAwaitingReading(at: date)
                    && !item.provider.isIndividuallyStale($0, now: date)
            }
        }
    }
}

struct WidgetPreviewStyle: Equatable {
    var family: WidgetFamily
    var renderingMode: WidgetRenderingMode = .fullColor
}

extension EnvironmentValues {
    @Entry var widgetPreviewStyle: WidgetPreviewStyle? = nil
}
