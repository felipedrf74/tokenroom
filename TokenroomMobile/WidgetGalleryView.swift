#if DEBUG
import SwiftUI
import WidgetKit

struct WidgetGalleryView: View {
    var cache: ReadingCache
    var date: Date = .now

    private let homeSizes: [(family: WidgetFamily, size: CGSize)] = [
        (.systemSmall, CGSize(width: 170, height: 170)),
        (.systemMedium, CGSize(width: 364, height: 170)),
        (.systemLarge, CGSize(width: 364, height: 382)),
    ]
    private let lockSizes: [(family: WidgetFamily, size: CGSize)] = [
        (.accessoryCircular, CGSize(width: 76, height: 76)),
        (.accessoryRectangular, CGSize(width: 172, height: 76)),
        (.accessoryInline, CGSize(width: 250, height: 24)),
    ]

    private let compactSizes: [(family: WidgetFamily, size: CGSize)] = [
        (.systemSmall, CGSize(width: 155, height: 155)),
        (.systemMedium, CGSize(width: 329, height: 155)),
        (.systemLarge, CGSize(width: 329, height: 345)),
    ]

    var page = "home"

    private var eventful: ReadingCache {
        var result = cache
        let limit = result.items.lastIndex { $0.provider.windows.contains(where: \.isMetered) }
        for index in result.items.indices {
            if index == limit, index > 2 {
                for window in result.items[index].provider.windows.indices where result.items[index].provider.windows[window].isMetered {
                    result.items[index].provider.windows[window].used = 100
                }
            } else if index == 1 {
                result.items[index].provider.checkedAt = date.addingTimeInterval(-2 * 3600)
                result.items[index].provider.fetchedAt = date.addingTimeInterval(-2 * 3600)
            } else if index == 2, !result.items[index].provider.windows.isEmpty {
                result.items[index].provider.windows[0].resetsAt = date.addingTimeInterval(48 * 60 + 12)
            }
        }
        return result
    }

    private func card(_ family: WidgetFamily, size: CGSize, mode: WidgetRenderingMode = .fullColor, style: WidgetStyleOption = .recommended,
                      cache: ReadingCache? = nil, arrangement: WidgetArrangement = WidgetArrangement()) -> some View {
        widget(family, size: size, mode: mode, style: style, cache: cache, arrangement: arrangement)
            .background(mode == .fullColor ? AnyShapeStyle(.background) : AnyShapeStyle(.blue.opacity(0.25)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if page == "lock" {
                    HStack(spacing: 14) {
                        ForEach(lockSizes.prefix(2), id: \.family) { item in
                            widget(item.family, size: item.size, mode: .vibrant)
                        }
                    }
                    .padding(12)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .environment(\.colorScheme, .dark)
                    widget(.accessoryInline, size: CGSize(width: 250, height: 24), mode: .vibrant)
                        .environment(\.colorScheme, .dark)
                        .padding(8)
                        .background(.black.opacity(0.55), in: Capsule())
                    HStack(spacing: 14) {
                        widget(.systemSmall, size: CGSize(width: 170, height: 170), mode: .accented)
                            .background(.blue.opacity(0.25), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        widget(.systemSmall, size: CGSize(width: 170, height: 170), mode: .fullColor)
                            .background(.background, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .environment(\.colorScheme, .dark)
                    }
                    widget(.systemMedium, size: CGSize(width: 364, height: 170), mode: .fullColor)
                        .background(.background, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .environment(\.colorScheme, .dark)
                    if let activity = sampleActivity {
                        SessionLockScreenView(attributes: activity.attributes, state: activity.state)
                            .frame(width: 370)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .environment(\.colorScheme, .dark)
                    }
                } else if page == "compact" {
                    card(.systemMedium, size: compactSizes[1].size, style: .list)
                    card(.systemMedium, size: compactSizes[1].size, style: .tiles)
                    HStack(spacing: 14) {
                        card(.systemSmall, size: compactSizes[0].size, style: .list)
                        card(.systemSmall, size: compactSizes[0].size, style: .tiles)
                    }
                    card(.systemLarge, size: compactSizes[2].size, style: .list)
                    card(.systemLarge, size: compactSizes[2].size, style: .tiles)
                } else if page == "few" {
                    var few = cache
                    let _ = few.items = Array(cache.items.prefix(2))
                    card(.systemMedium, size: homeSizes[1].size, style: .list, cache: few)
                    card(.systemMedium, size: homeSizes[1].size, style: .tiles, cache: few)
                    card(.systemLarge, size: homeSizes[2].size, style: .list, cache: few)
                } else if page == "states" {
                    let own = WidgetArrangement(order: .manual, sequence: eventful.items.map(\.id), hidden: [eventful.items.first?.id ?? ""])
                    card(.systemMedium, size: homeSizes[1].size, style: .list, cache: eventful, arrangement: own)
                    card(.systemMedium, size: homeSizes[1].size, style: .tiles, cache: eventful, arrangement: own)
                    card(.systemMedium, size: homeSizes[1].size, mode: .accented, style: .list, cache: eventful, arrangement: own)
                    card(.systemMedium, size: homeSizes[1].size, mode: .accented, style: .tiles, cache: eventful, arrangement: own)
                    card(.systemLarge, size: homeSizes[2].size, style: .list, cache: eventful, arrangement: own)
                    card(.systemLarge, size: homeSizes[2].size, style: .tiles, cache: eventful, arrangement: own)
                    let twoWindows = WidgetArrangement(order: .manual, sequence: cache.items.filter { $0.provider.windows.filter(\.isMetered).count > 1 }.map(\.id))
                    HStack(spacing: 14) {
                        card(.systemSmall, size: homeSizes[0].size, style: .tiles, cache: cache, arrangement: twoWindows)
                        card(.systemSmall, size: homeSizes[0].size, style: .list, cache: cache, arrangement: twoWindows)
                    }
                    let balance = WidgetArrangement(order: .manual, sequence: eventful.items.filter { !$0.provider.windows.contains(where: \.isMetered) }.map(\.id))
                    card(.systemMedium, size: homeSizes[1].size, style: .list, cache: cache, arrangement: balance)
                    card(.systemMedium, size: homeSizes[1].size, style: .tiles, cache: cache, arrangement: balance)
                    var aged = cache
                    let _ = aged.items.indices.filter { !aged.items[$0].provider.windows.contains(where: \.isMetered) }.forEach { index in
                        aged.items[index].provider.checkedAt = date.addingTimeInterval(-2 * 3600)
                        aged.items[index].provider.fetchedAt = date.addingTimeInterval(-2 * 3600)
                    }
                    card(.systemMedium, size: homeSizes[1].size, style: .tiles, cache: aged, arrangement: balance)
                    card(.systemMedium, size: homeSizes[1].size, cache: eventful, arrangement: WidgetArrangement(hidden: Set(eventful.items.map(\.id))))
                } else if page == "activity" {
                    activityGallery
                } else if page == "edge" {
                    edgeGallery
                } else {
                    let style: WidgetStyleOption = page == "tiles" ? .tiles : page == "list" ? .list : .recommended
                    ForEach(homeSizes, id: \.family) { item in
                        card(item.family, size: item.size, style: style)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.gray.opacity(0.25))
    }

    private struct ActivitySample: Identifiable {
        var id: String
        var label: String
        var attributes: SessionActivityAttributes
        var state: SessionActivityAttributes.ContentState
    }

    private var activitySamples: [ActivitySample] {
        func attrs(_ provider: Provider, title: String = "5-hour", seconds: Double = 5 * 3600) -> SessionActivityAttributes {
            SessionActivityAttributes(
                providerID: provider.rawValue,
                providerName: provider.displayName,
                shortName: provider.shortName,
                monogram: provider.monogram,
                tint: provider.tintHex,
                windowID: "session",
                windowTitle: title,
                windowSeconds: seconds
            )
        }
        return [
            ActivitySample(
                id: "live",
                label: "Live · on pace",
                attributes: attrs(.openai),
                state: SessionActivityAttributes.ContentState(
                    used: 22, resetsAt: date.addingTimeInterval(3 * 3600 + 40 * 60),
                    isStale: false, checkedAt: date.addingTimeInterval(-120), paceTone: .secondaryTrack
                )
            ),
            ActivitySample(
                id: "near",
                label: "Near limit · dark brand",
                attributes: attrs(.kimiCode),
                state: SessionActivityAttributes.ContentState(
                    used: 84, resetsAt: date.addingTimeInterval(2 * 3600 + 15 * 60),
                    isStale: false, checkedAt: date.addingTimeInterval(-120), paceTone: .early(65)
                )
            ),
            ActivitySample(
                id: "reached",
                label: "Limit reached · dark brand",
                attributes: attrs(.opencodeGo),
                state: SessionActivityAttributes.ContentState(
                    used: 100, resetsAt: date.addingTimeInterval(47 * 60),
                    isStale: false, checkedAt: date.addingTimeInterval(-120), paceTone: .exhausted
                )
            ),
            ActivitySample(
                id: "stale",
                label: "Stale before reset",
                attributes: attrs(.claude),
                state: SessionActivityAttributes.ContentState(
                    used: 64, resetsAt: date.addingTimeInterval(2 * 3600 + 10 * 60),
                    isStale: true, checkedAt: date.addingTimeInterval(-2 * 3600), paceTone: .early(40)
                ).shown(isStale: true, now: date)
            ),
            ActivitySample(
                id: "awaiting",
                label: "Awaiting reading",
                attributes: attrs(.openai),
                state: SessionActivityAttributes.ContentState(
                    used: 78, resetsAt: date.addingTimeInterval(-60),
                    isStale: true, awaitingReading: true, checkedAt: date.addingTimeInterval(-300), paceTone: .early(60)
                ).shown(isStale: false, now: date)
            ),
        ]
    }

    private var darkBrandCompactSamples: [ActivitySample] {
        func sample(_ id: String, _ provider: Provider, used: Double, tone: PaceTone, isStale: Bool = false, awaiting: Bool = false) -> ActivitySample {
            let attrs = SessionActivityAttributes(
                providerID: provider.rawValue,
                providerName: provider.displayName,
                shortName: provider.shortName,
                monogram: provider.monogram,
                tint: provider.tintHex,
                windowID: "session",
                windowTitle: "5-hour",
                windowSeconds: 5 * 3600
            )
            let state = SessionActivityAttributes.ContentState(
                used: used,
                resetsAt: awaiting ? date.addingTimeInterval(-60) : date.addingTimeInterval(2 * 3600),
                isStale: isStale,
                awaitingReading: awaiting ? true : nil,
                checkedAt: isStale ? date.addingTimeInterval(-2 * 3600) : date.addingTimeInterval(-120),
                paceTone: tone
            ).shown(isStale: isStale, now: date)
            return ActivitySample(id: id, label: provider.shortName, attributes: attrs, state: state)
        }
        return [
            sample("kimi", .kimiCode, used: 84, tone: .early(65)),
            sample("opencode", .opencodeGo, used: 100, tone: .exhausted),
            sample("copilot", .copilot, used: 45, tone: .onTrack),
            sample("vercel", .vercelGateway, used: 62, tone: .early(40)),
            sample("claude-stale", .claude, used: 64, tone: .early(40), isStale: true),
            sample("gpt-awaiting", .openai, used: 78, tone: .early(60), isStale: true, awaiting: true),
        ]
    }

    @ViewBuilder
    private var activityGallery: some View {
        VStack(spacing: 14) {
            ForEach(activitySamples) { sample in
                SessionLockScreenView(attributes: sample.attributes, state: sample.state)
                    .frame(width: 370)
                    .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .environment(\.colorScheme, .dark)
            }
            VStack(spacing: 10) {
                ForEach(stride(from: 0, to: darkBrandCompactSamples.count, by: 2).map { $0 }, id: \.self) { index in
                    HStack(spacing: 12) {
                        compactIslandPreview(darkBrandCompactSamples[index])
                        if index + 1 < darkBrandCompactSamples.count {
                            compactIslandPreview(darkBrandCompactSamples[index + 1])
                        }
                    }
                }
                HStack(spacing: 22) {
                    minimalIslandPreview(activitySamples[0])
                    minimalIslandPreview(activitySamples[1])
                    minimalIslandPreview(activitySamples[2])
                    minimalIslandPreview(activitySamples[4])
                }
            }
            .environment(\.colorScheme, .dark)
            ForEach(activitySamples) { sample in
                expandedIslandPreview(sample)
                    .environment(\.colorScheme, .dark)
            }
            VStack(spacing: 10) {
                ForEach(stride(from: 0, to: activitySamples.count, by: 2).map { $0 }, id: \.self) { index in
                    HStack(spacing: 10) {
                        smallActivityPreview(activitySamples[index])
                        if index + 1 < activitySamples.count {
                            smallActivityPreview(activitySamples[index + 1])
                        }
                    }
                }
            }
            .environment(\.colorScheme, .dark)
        }
    }

    private func compactIslandPreview(_ sample: ActivitySample) -> some View {
        let keyline = SessionActivityIslandStyle.keylineColor(attributes: sample.attributes, state: sample.state)
        return HStack(spacing: 0) {
            SessionIslandCompactLeading(attributes: sample.attributes, state: sample.state)
            Spacer(minLength: 44)
            SessionIslandCompactTrailing(state: sample.state)
        }
        .padding(.horizontal, 12)
        .frame(width: 170, height: 36)
        .background(.black, in: Capsule())
        .overlay(Capsule().strokeBorder(keyline, lineWidth: 1.5))
    }

    private func minimalIslandPreview(_ sample: ActivitySample) -> some View {
        let keyline = SessionActivityIslandStyle.keylineColor(attributes: sample.attributes, state: sample.state)
        return SessionIslandMinimal(attributes: sample.attributes, state: sample.state)
            .scaleEffect(0.72)
            .frame(width: 44, height: 44)
            .background(.black, in: Circle())
            .overlay(Circle().strokeBorder(keyline, lineWidth: 1.5))
    }

    private func expandedIslandPreview(_ sample: ActivitySample) -> some View {
        let keyline = SessionActivityIslandStyle.keylineColor(attributes: sample.attributes, state: sample.state)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                SessionIslandExpandedLeading(attributes: sample.attributes, isStale: sample.state.isStale)
                Spacer(minLength: 8)
                SessionIslandExpandedTrailing(state: sample.state)
            }
            SessionIslandExpandedBottom(attributes: sample.attributes, state: sample.state)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(width: 370)
        .background(.black, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 40, style: .continuous).strokeBorder(keyline, lineWidth: 1.5))
    }

    private func smallActivityPreview(_ sample: ActivitySample) -> some View {
        SessionLockScreenView(attributes: sample.attributes, state: sample.state)
            .environment(\.activityFamily, .small)
            .frame(width: 180, alignment: .leading)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var edgeCache: ReadingCache {
        let day: TimeInterval = 86_400
        let hour: TimeInterval = 3600
        func makeItem(_ provider: Provider, windows: [RelayWindow], state: String = "live", checkedAgo: TimeInterval = 120, origin: CollectorKind = .mac) -> ReadingCache.Item {
            let reading = RelayProvider(
                id: provider.rawValue,
                name: provider.displayName,
                shortName: provider.shortName,
                monogram: provider.monogram,
                tint: provider.tintHex,
                state: state,
                message: nil,
                checkedAt: date.addingTimeInterval(-checkedAgo),
                fetchedAt: date.addingTimeInterval(-checkedAgo),
                plan: "Pro",
                primaryWindowID: windows.first?.id,
                windows: windows
            )
            return ReadingCache.Item(provider: reading, source: origin == .thisPhone ? MobileStore.localLabel : "Mac", history: [:], origin: origin)
        }
        let items: [ReadingCache.Item] = [
            makeItem(.openai, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 78, resetsAt: date.addingTimeInterval(3 * day + 2 * hour), periodSec: 7 * day),
                RelayWindow(id: "session", kind: "session", title: "Session", used: 22, resetsAt: date.addingTimeInterval(3 * hour + 40 * 60), periodSec: 5 * hour),
            ], origin: .thisPhone),
            makeItem(.antigravity, windows: [
                RelayWindow(id: "gemini-weekly", kind: "weekly", title: "Gemini weekly", used: 38, resetsAt: date.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
                RelayWindow(id: "3p-weekly", kind: "weekly", title: "Other models weekly", used: 100, resetsAt: date.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
                RelayWindow(id: "gemini-5h", kind: "session", title: "Gemini session", used: 100, resetsAt: date.addingTimeInterval(95 * 60), periodSec: 5 * hour),
            ]),
            makeItem(.claude, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 64, resetsAt: date.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
                RelayWindow(id: "limit-opus", kind: "weekly", title: "Opus weekly", used: 100, resetsAt: date.addingTimeInterval(2 * day + 5 * hour), periodSec: 7 * day),
                RelayWindow(id: "session", kind: "session", title: "Session", used: 18, resetsAt: date.addingTimeInterval(2 * hour + 10 * 60), periodSec: 5 * hour),
            ]),
            makeItem(.devin, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 0, resetsAt: date.addingTimeInterval(6 * day), periodSec: 7 * day),
            ]),
            makeItem(.copilot, windows: [
                RelayWindow(id: "premium_interactions", kind: "monthly", title: "Premium requests", used: 100, resetsAt: date.addingTimeInterval(8 * day), periodSec: 30 * day),
            ]),
            makeItem(.vercelGateway, windows: [
                RelayWindow(id: "monthly", kind: "monthly", title: "This month", used: 52, resetsAt: date.addingTimeInterval(12 * day), periodSec: 30 * day),
            ]),
            makeItem(.opencodeGo, windows: [
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 100, resetsAt: date.addingTimeInterval(48 * 60), periodSec: 7 * day),
            ]),
        ]
        return ReadingCache(savedAt: date, isSample: false, items: items)
    }

    @ViewBuilder
    private var edgeGallery: some View {
        let nonSampleLockOrder = WidgetArrangement(order: .manual, sequence: [Provider.openai.rawValue, Provider.antigravity.rawValue, Provider.vercelGateway.rawValue])
        let healthyLockOrder = WidgetArrangement(order: .manual, sequence: [Provider.openai.rawValue, Provider.vercelGateway.rawValue, Provider.devin.rawValue])
        let pairedOrder = WidgetArrangement(order: .manual, sequence: [Provider.antigravity.rawValue, Provider.claude.rawValue, Provider.devin.rawValue, Provider.opencodeGo.rawValue, Provider.copilot.rawValue])
        let phoneOrder = WidgetArrangement(order: .manual, sequence: [Provider.openai.rawValue, Provider.vercelGateway.rawValue, Provider.devin.rawValue, Provider.claude.rawValue, Provider.copilot.rawValue])
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                widget(.accessoryCircular, size: lockSizes[0].size, mode: .vibrant, cache: edgeCache, arrangement: healthyLockOrder)
                widget(.accessoryRectangular, size: lockSizes[1].size, mode: .vibrant, cache: edgeCache, arrangement: healthyLockOrder)
            }
            .padding(12)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .environment(\.colorScheme, .dark)
            HStack(spacing: 14) {
                widget(.accessoryCircular, size: lockSizes[0].size, mode: .vibrant, cache: cache)
                widget(.accessoryRectangular, size: lockSizes[1].size, mode: .vibrant, cache: edgeCache, arrangement: nonSampleLockOrder)
            }
            .padding(12)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .environment(\.colorScheme, .dark)
            card(.systemMedium, size: homeSizes[1].size, style: .list, cache: edgeCache, arrangement: phoneOrder)
            card(.systemMedium, size: homeSizes[1].size, style: .list, cache: edgeCache, arrangement: pairedOrder)
            card(.systemMedium, size: homeSizes[1].size, style: .tiles, cache: edgeCache, arrangement: pairedOrder)
            card(.systemMedium, size: homeSizes[1].size, mode: .accented, style: .tiles, cache: edgeCache, arrangement: pairedOrder)
            HStack(spacing: 14) {
                card(.systemSmall, size: homeSizes[0].size, style: .tiles, cache: edgeCache, arrangement: pairedOrder)
                card(.systemSmall, size: homeSizes[0].size, mode: .accented, style: .tiles, cache: edgeCache, arrangement: pairedOrder)
            }
        }
    }

    private var sampleActivity: (attributes: SessionActivityAttributes, state: SessionActivityAttributes.ContentState)? {
        for item in cache.items {
            let provider = item.provider
            guard let window = LiveActivities.candidate(in: provider, now: date), let resetsAt = window.resetsAt else { continue }
            return (
                SessionActivityAttributes(providerID: provider.id, providerName: provider.name, shortName: provider.shortName, monogram: provider.monogram, tint: provider.tint, windowID: window.id, windowTitle: window.displayTitle, windowSeconds: window.periodSec),
                SessionActivityAttributes.ContentState(used: window.used, resetsAt: resetsAt, isStale: !provider.isLive,
                                                       paceTone: provider.paceTone(for: window, pace: item.pace(for: window, now: date), now: date))
            )
        }
        return nil
    }

    private func widget(_ family: WidgetFamily, size: CGSize, mode: WidgetRenderingMode, style: WidgetStyleOption = .recommended,
                        cache shown: ReadingCache? = nil, arrangement: WidgetArrangement = WidgetArrangement()) -> some View {
        UsageWidgetView(entry: ReadingsEntry.make(shown ?? cache, choice: .automatic, arrangement: arrangement, style: style, date: date))
            .environment(\.widgetPreviewStyle, WidgetPreviewStyle(family: family, renderingMode: mode))
            .padding(family == .accessoryInline || family == .accessoryCircular || family == .accessoryRectangular ? 0 : 16)
            .frame(width: size.width, height: size.height)
    }
}
#endif
