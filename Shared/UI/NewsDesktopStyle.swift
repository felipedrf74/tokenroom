import SwiftUI

#if os(macOS)
struct MacNewsPanel<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MacNewsRevealsActions: ViewModifier {
    @State private var isHovering = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .environment(\.newsActionsRevealed, isHovering || voiceOver)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
    }
}

extension View {
    func macNewsRevealsActions() -> some View { modifier(MacNewsRevealsActions()) }
}

struct MacNewsRowAction<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.newsActionsRevealed) private var revealed
    @FocusState private var isFocused: Bool
    var body: some View {
        content().focused($isFocused).opacity(revealed || isFocused ? 1 : 0.55)
    }
}

struct MacNewsHeader: View {
    var title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacNewsActiveStatusStrip: View {
    var stories: [NewsBriefingStory]
    var overflow: Int
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("Active status", systemImage: "waveform.path.ecg")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TokenroomTokens.accentText)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                NewsNavigationLink(overflow > 0 ? "+\(overflow) more · See all" : "See all") {
                    NewsCollectionView(news: news, library: library, collection: .status)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("See all active status reports")
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(stories.enumerated()), id: \.element.id) { index, story in
                    if index > 0 { Divider().padding(.vertical, 6) }
                    NewsNavigationLink {
                        NewsStoryDetail(item: story.item, library: library, cluster: story.cluster, reason: story.reason)
                    } label: {
                        HStack(alignment: .center, spacing: 10) {
                            NewsSourceMark(sourceID: story.item.sourceID, name: story.item.source, size: 20)
                            Text(story.item.source)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .fixedSize()
                            Text(story.displayTitle)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .multilineTextAlignment(.leading)
                            if let date = story.item.updatedAt ?? story.item.publisherPublishedAt ?? story.item.published {
                                Text(RelativeTime.ago(date))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule()
                .fill(TokenroomTokens.accentText)
                .frame(width: 3)
                .padding(.vertical, 10)
                .padding(.leading, 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5))
    }
}

struct MacNewsModelHero: View {
    var model: ModelRelease
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary

    var body: some View {
        MacNewsPanel(spacing: 12) {
            HStack(spacing: 10) {
                LabMark(vendor: model.vendor, name: model.vendorName, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.vendorName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Text(RelativeTime.ago(model.created))
                        if NewsEditions.isRecentModel(model), news.isNew(model.newsDate) { NewBadge() }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            NewsNavigationLink { NewsModelDetail(model: model, library: library) } label: {
                Text(model.shortName)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            if let specs = modelSpecs {
                Text(specs)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                NewsNavigationLink { NewsModelDetail(model: model, library: library) } label: {
                    HStack(spacing: 6) {
                        Text("View model")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(TokenroomTokens.newsActionFill, in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                NewsSaveButton(library: library, item: model.bookmark(), compact: true).buttonStyle(.borderless)
            }
            .padding(.top, 2)
        }
        .macNewsRevealsActions()
        .contextMenu {
            let bookmark = model.bookmark()
            Button(library.isSaved(id: bookmark.id, aliases: bookmark.aliases) ? "Remove from saved" : "Save") {
                if library.isSaved(id: bookmark.id, aliases: bookmark.aliases) {
                    _ = library.remove(id: bookmark.id, aliases: bookmark.aliases)
                } else {
                    _ = library.save(bookmark)
                }
            }
            if let url = model.link {
                Link("Open original", destination: url)
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
    }

    private var modelSpecs: String? {
        var parts: [String] = []
        if let context = model.contextText { parts.append("\(context) context") }
        if let prompt = model.promptPrice, let completion = model.completionPrice {
            if prompt == 0, completion == 0 { parts.append("Free") }
            else { parts.append("\(ModelPrice.text(prompt)) in · \(ModelPrice.text(completion)) out per 1M tokens") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct MacNewsSectionHeading<Destination: View>: View {
    var title: String
    @ViewBuilder var destination: () -> Destination
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            NewsNavigationLink("See all", destination: destination)
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("See all \(title)")
        }
    }
}

struct MacNewsStoryActions: View {
    var item: FeedItem
    @Bindable var library: NewsLibrary
    var showsOverflow = true
    var body: some View {
        HStack(spacing: 6) {
            NewsSaveButton(library: library, item: item.bookmark(), compact: true).buttonStyle(.borderless)
            if showsOverflow, let url = item.link {
                MacNewsRowAction {
                    Menu {
                        Link("Open original", destination: url)
                        ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    } label: { Image(systemName: "ellipsis").frame(width: 20, height: 24) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .tint(.secondary)
                        .accessibilityLabel("More actions for \(item.displayTitle)")
                        .help("More actions")
                }
            }
        }
    }
}

struct MacNewsStoryRow: View {
    var item: FeedItem
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var compact = false
    var briefingStory: NewsBriefingStory? = nil
    var body: some View {
        let bookmark = item.bookmark()
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        HStack(alignment: .top, spacing: 12) {
            NewsNavigationLink {
                NewsStoryDetail(item: item, library: library, cluster: briefingStory?.cluster, reason: briefingStory?.reason)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    NewsSourceMark(sourceID: item.sourceID, name: item.source, size: compact ? 24 : 28)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.source)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            if let date = item.publisherPublishedAt ?? item.updatedAt ?? item.published {
                                Text("·").font(.caption).foregroundStyle(.tertiary)
                                Text((item.publisherPublishedAt == nil && item.updatedAt != nil ? "Updated " : "") + RelativeTime.ago(date))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            if news.isNew(item.newsDate) { NewBadge() }
                            if library.isRead(id: item.stableID, aliases: item.aliasIDs) {
                                Text("Read").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        Text(briefingStory?.displayTitle ?? item.displayTitle)
                            .font(.system(size: compact ? 13 : 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        if let reason = briefingStory?.rowReason, !reason.isEmpty {
                            Text(reason)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            MacNewsStoryActions(item: item, library: library, showsOverflow: !compact)
        }
        .padding(.vertical, 10)
        .macNewsRevealsActions()
        .contextMenu {
            Button(saved ? "Remove from saved" : "Save") {
                if saved { _ = library.remove(id: bookmark.id, aliases: bookmark.aliases) }
                else { _ = library.save(bookmark) }
            }
            if let url = item.link {
                Link("Open original", destination: url)
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
    }
}

struct MacNewsStoryList: View {
    var items: [FeedItem]
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var compact = false
    var briefingStories: [String: NewsBriefingStory] = [:]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.stableID) { index, item in
                if index > 0 { Divider() }
                MacNewsStoryRow(item: item, news: news, library: library, compact: compact, briefingStory: briefingStories[item.stableID])
            }
        }
    }
}

struct MacNewsHero: View {
    var item: FeedItem
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var briefingStory: NewsBriefingStory? = nil

    var body: some View {
        let bookmark = item.bookmark()
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        MacNewsPanel(spacing: 12) {
            HStack(spacing: 10) {
                NewsSourceMark(sourceID: item.sourceID, name: item.source, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.source)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text((item.kind ?? .officialAnnouncement).label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        if let date = item.publisherPublishedAt ?? item.updatedAt ?? item.published {
                            Text(RelativeTime.ago(date)).monospacedDigit()
                        }
                        if news.isNew(item.newsDate) { NewBadge() }
                        if library.isRead(id: item.stableID, aliases: item.aliasIDs) { Text("Read").foregroundStyle(.tertiary) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            NewsNavigationLink { NewsStoryDetail(item: item, library: library, cluster: briefingStory?.cluster, reason: briefingStory?.reason) } label: {
                Text(briefingStory?.displayTitle ?? item.displayTitle)
                    .font(.system(size: 28, weight: .semibold, design: .serif))
                    .lineSpacing(3)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            if let reason = briefingStory?.reason, !reason.isEmpty {
                Text(reason)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if let excerpt = item.displayExcerpt, !excerpt.isEmpty {
                Text(excerpt)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                NewsNavigationLink { NewsStoryDetail(item: item, library: library, cluster: briefingStory?.cluster, reason: briefingStory?.reason) } label: {
                    HStack(spacing: 6) {
                        Text("Read article")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(TokenroomTokens.newsActionFill, in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                MacNewsStoryActions(item: item, library: library)
            }
            .padding(.top, 4)
        }
        .macNewsRevealsActions()
        .contextMenu {
            Button(saved ? "Remove from saved" : "Save") {
                if saved { _ = library.remove(id: bookmark.id, aliases: bookmark.aliases) }
                else { _ = library.save(bookmark) }
            }
            if let url = item.link {
                Link("Open original", destination: url)
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
    }
}

struct MacNewsModelCard: View {
    var model: ModelRelease
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        let bookmark = model.bookmark()
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        HStack(alignment: .top, spacing: 12) {
            NewsNavigationLink { NewsModelDetail(model: model, library: library) } label: {
                HStack(alignment: .top, spacing: 12) {
                    LabMark(vendor: model.vendor, name: model.vendorName, size: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.shortName).font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text([model.vendorName, model.contextText.map { "\($0) context" }].compactMap(\.self).joined(separator: " · "))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        if let expires = model.expires {
                            Label("Retires \(expires.formatted(date: .abbreviated, time: .omitted))", systemImage: "hourglass")
                                .font(.caption).foregroundStyle(.primary)
                        } else if NewsEditions.isRecentModel(model), news.isNew(model.newsDate) { NewBadge() }
                    }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            NewsSaveButton(library: library, item: bookmark, compact: true).buttonStyle(.borderless)
        }
        .macNewsRevealsActions()
        .contextMenu {
            Button(saved ? "Remove from saved" : "Save") {
                if saved { _ = library.remove(id: bookmark.id, aliases: bookmark.aliases) }
                else { _ = library.save(bookmark) }
            }
            if let url = model.link {
                Link("Open original", destination: url)
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
    }
}
#endif
