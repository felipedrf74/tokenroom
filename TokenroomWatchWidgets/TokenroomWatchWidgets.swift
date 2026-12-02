import AppIntents
import SwiftUI
import WidgetKit

@main
struct TokenroomWatchWidgets: WidgetBundle {
    var body: some Widget {
        UsageComplication()
        ResetSoonWidget()
    }
}

struct ComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry {
        ComplicationEntry(date: .now, items: SampleData.cache().items)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (ComplicationEntry) -> Void) {
        let saved = RelayReadings.cached(at: ReadingCache.defaultURL)
        let cache = context.isPreview && (saved?.items.isEmpty ?? true) ? SampleData.cache() : saved
        completion(ComplicationEntry(date: .now, items: cache?.presented(at: .now).items ?? [], isSample: cache?.isSample ?? false))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<ComplicationEntry>) -> Void) {
        let widget = "watch-\(context.family)"
        Task {
            let now = Date.now
            let reloads = WidgetReloadLog.record(widget, at: now)
            let cache = await RelayReadings.cache(at: ReadingCache.defaultURL, maxAge: 15 * 60, budget: 6, now: now)
            let horizon = now.addingTimeInterval(8 * 3600)
            let boundaries = cache?.boundaryEntries(after: now, until: horizon) { date in
                Set(cache?.presented(at: date).items.prefix(3).map(\.id) ?? [])
            } ?? []
            let entries = ([now] + boundaries).map { date in
                ComplicationEntry(date: date, items: cache?.presented(at: date).items ?? [], isSample: cache?.isSample ?? false)
            }
            completion(Timeline(entries: entries, policy: .after(cache?.nextReload(after: now, reloads: reloads) ?? WidgetSchedule.nextReload(after: now, items: [], reloads: reloads))))
        }
    }
}

struct UsageComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "watch.usage", provider: ComplicationProvider()) { entry in
            ComplicationView(entry: entry)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Usage")
        .description("Your most urgent limit, or the three most used.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct WindowIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Usage Window"

    @Parameter(title: "Provider")
    var providerID: String?

    @Parameter(title: "Window")
    var windowID: String?

    init() {}

    init(providerID: String, windowID: String) {
        self.providerID = providerID
        self.windowID = windowID
    }
}

struct ResetSoonEntry: RelevanceEntry {
    var item: ReadingCache.Item?
    var windowID: String?
    var isSample = false
}

struct ResetSoonProvider: RelevanceEntriesProvider {
    func relevance() async -> WidgetRelevance<WindowIntent> {
        let now = Date.now
        let items = RelayReadings.cached(at: ReadingCache.defaultURL)?.presented(at: now).items ?? []
        let attributes = items.flatMap { item in
            WidgetSchedule.relevance(of: item.provider, now: now).map { relevant in
                WidgetRelevanceAttribute(
                    configuration: WindowIntent(providerID: item.id, windowID: relevant.window.id),
                    context: .date(range: relevant.span, kind: .default)
                )
            }
        }
        return WidgetRelevance(attributes)
    }

    func entry(configuration: WindowIntent, context: Context) async throws -> ResetSoonEntry {
        let cache = RelayReadings.cached(at: ReadingCache.defaultURL)
        guard let id = configuration.providerID, let windowID = configuration.windowID,
              let item = cache?.presented(at: .now).items.reading(for: id, windowID: windowID, provider: \.provider),
              let window = item.provider.linkedWindow(providerID: id, windowID: windowID) else {
            return ResetSoonEntry(isSample: cache?.isSample ?? false)
        }
        return ResetSoonEntry(item: item, windowID: window.id, isSample: cache?.isSample ?? false)
    }

    func placeholder(context: Context) -> ResetSoonEntry {
        let item = SampleData.cache().items.first { $0.id == Provider.claude.rawValue }
        return ResetSoonEntry(item: item, windowID: "session")
    }
}

struct ResetSoonWidget: Widget {
    var body: some WidgetConfiguration {
        RelevanceConfiguration(kind: "watch.resetSoon", provider: ResetSoonProvider()) { entry in
            ResetSoonView(item: entry.item, windowID: entry.windowID, isSample: entry.isSample)
        }
        .configurationDisplayName("Resets Soon")
        .description("Shows up in the Smart Stack when a limit is at 80% or nears its reset.")
    }
}
