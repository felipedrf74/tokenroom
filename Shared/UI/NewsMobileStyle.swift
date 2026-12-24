import SwiftUI

#if os(iOS)
enum MobileNewsPalette {
    static let canvas = Color(uiColor: .systemGroupedBackground)
}

struct MobileNewsPanel<Content: View>: View {
    var verticalPadding: CGFloat = 16
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, verticalPadding)
            .background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct MobileNewsPageHeading<Choices: View>: View {
    var title: String
    var filterName: String
    var filter: String
    @ViewBuilder var choices: () -> Choices
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .center))
        layout {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu(content: choices) {
                HStack(spacing: 4) {
                    Text(filter)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }.font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
            }.accessibilityLabel("\(filterName): \(filter)")
        }
    }
}

struct MobileNewsActiveStatusStrip: View {
    var stories: [NewsBriefingStory]
    var overflow: Int
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MobileNewsPanel(verticalPadding: 12) {
            let headerLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            headerLayout {
                Label("Active status", systemImage: "waveform.path.ecg")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TokenroomTokens.accentText)
                    .accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize { Spacer() }
                NewsNavigationLink(overflow > 0 ? "+\(overflow) more · See all" : "See all") {
                    NewsCollectionView(news: news, library: library, collection: .status)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("See all active status reports")
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(stories.enumerated()), id: \.element.id) { index, story in
                    if index > 0 { Divider().padding(.vertical, 6) }
                    NewsNavigationLink {
                        NewsStoryDetail(item: story.item, library: library, cluster: story.cluster, reason: story.reason)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            NewsSourceMark(sourceID: story.item.sourceID, name: story.item.source, size: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(story.item.source)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if let date = story.item.updatedAt ?? story.item.publisherPublishedAt ?? story.item.published {
                                        Text("·").font(.caption).foregroundStyle(.tertiary)
                                        Text(RelativeTime.ago(date))
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(story.displayTitle)
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .multilineTextAlignment(.leading)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 4)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44, alignment: .top)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .overlay(alignment: .leading) {
            Capsule()
                .fill(TokenroomTokens.accentText)
                .frame(width: 3)
                .padding(.vertical, 12)
                .padding(.leading, 4)
        }
    }
}

struct MobileNewsModelHero: View {
    var model: ModelRelease
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let bookmark = model.bookmark()
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        MobileNewsPanel {
            HStack(alignment: .center, spacing: 10) {
                LabMark(vendor: model.vendor, name: model.vendorName, size: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.vendorName).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Text(RelativeTime.ago(model.created)).monospacedDigit()
                        if NewsEditions.isRecentModel(model), news.isNew(model.newsDate) { NewBadge() }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            NewsNavigationLink { NewsModelDetail(model: model, library: library) } label: {
                Text(model.shortName)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let specs = modelSpecs {
                Text(specs).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
            layout {
                NewsNavigationLink { NewsModelDetail(model: model, library: library) } label: {
                    HStack(spacing: 8) { Text("View model"); Image(systemName: "arrow.right") }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44).padding(.horizontal, 16)
                        .foregroundStyle(.white).background(TokenroomTokens.newsActionFill, in: Capsule())
                }.buttonStyle(.plain)
                if typeSize < .xxLarge { Spacer(minLength: 0) }
                NewsSaveButton(library: library, item: bookmark, compact: true, iconAlignment: typeSize < .xxLarge ? .trailing : .leading)
                    .buttonStyle(.plain)
            }
        }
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

    private var modelSpecs: String? {
        var parts: [String] = []
        if let context = model.contextText { parts.append("\(context) context") }
        if let prompt = model.promptPrice, let completion = model.completionPrice {
            if prompt == 0, completion == 0 { parts.append("Free") }
            else { parts.append("\(ModelPrice.text(prompt)) in · \(ModelPrice.text(completion)) out per 1M") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct MobileNewsStoryMetadata: View {
    var item: FeedItem
    var isNew: Bool
    var isRead: Bool
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { metadata }
            VStack(alignment: .leading, spacing: 2) { metadata }
        }.font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private var metadata: some View {
        if let date = item.publisherPublishedAt ?? item.updatedAt ?? item.published {
            Text((item.publisherPublishedAt == nil && item.updatedAt != nil ? "Updated " : "") + RelativeTime.ago(date))
                .monospacedDigit()
        }
        if isNew { NewBadge() }
        if isRead { Text("Read").foregroundStyle(.tertiary) }
    }
}

struct MobileNewsHero: View {
    var item: FeedItem
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var briefingStory: NewsBriefingStory? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var headlineSize = 23.0
    var body: some View {
        let bookmark = item.bookmark()
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        MobileNewsPanel {
            byline.frame(maxWidth: .infinity, alignment: .leading)
            NewsNavigationLink { NewsStoryDetail(item: item, library: library, cluster: briefingStory?.cluster, reason: briefingStory?.reason) } label: {
                Text(briefingStory?.displayTitle ?? item.displayTitle)
                    .font(.system(size: headlineSize, weight: .semibold, design: .serif))
                    .lineSpacing(2)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let reason = briefingStory?.reason, !reason.isEmpty {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            if !typeSize.isAccessibilitySize { heroExcerpt }
            heroActions
            if typeSize.isAccessibilitySize { heroExcerpt }
        }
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
    @ViewBuilder private var heroExcerpt: some View {
        if let excerpt = item.displayExcerpt, !excerpt.isEmpty {
            Text(excerpt).font(.subheadline).foregroundStyle(.secondary)
                .lineSpacing(2)
                .lineLimit(typeSize.isAccessibilitySize ? 4 : 3)
        }
    }
    private var byline: some View {
        HStack(alignment: .center, spacing: 10) {
            NewsSourceMark(sourceID: item.sourceID, name: item.source, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Text(item.source).font(.caption.weight(.semibold)).foregroundStyle(.primary).fixedSize()
                        Text("·").font(.caption).foregroundStyle(.tertiary)
                        Text((item.kind ?? .officialAnnouncement).label).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.source).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                        Text((item.kind ?? .officialAnnouncement).label).font(.caption).foregroundStyle(.secondary)
                    }
                }
                MobileNewsStoryMetadata(item: item, isNew: news.isNew(item.newsDate), isRead: library.isRead(id: item.stableID, aliases: item.aliasIDs))
            }
        }
    }
    private var heroActions: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        return layout {
            readAction
            if typeSize < .xxLarge { Spacer(minLength: 0) }
            NewsSaveButton(library: library, item: item.bookmark(), compact: true, iconAlignment: typeSize < .xxLarge ? .trailing : .leading)
                .buttonStyle(.plain)
        }
    }
    private var readAction: some View {
        NewsNavigationLink { NewsStoryDetail(item: item, library: library, cluster: briefingStory?.cluster, reason: briefingStory?.reason) } label: {
            HStack(spacing: 8) { Text("Read article"); Image(systemName: "arrow.right") }.font(.subheadline.weight(.semibold))
                .frame(minHeight: 44).padding(.horizontal, 16)
                .foregroundStyle(.white).background(TokenroomTokens.newsActionFill, in: Capsule())
        }.buttonStyle(.plain)
    }
}

struct MobileNewsStoryRow: View {
    var item: FeedItem
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var briefingStory: NewsBriefingStory? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let stacked = typeSize >= .xxLarge
        let bookmark = item.bookmark()
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
        layout {
            NewsNavigationLink { NewsStoryDetail(item: item, library: library, cluster: briefingStory?.cluster, reason: briefingStory?.reason) } label: {
                HStack(alignment: .top, spacing: 10) {
                    NewsSourceMark(sourceID: item.sourceID, name: item.source, size: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                Text(item.source).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                if let date = item.publisherPublishedAt ?? item.updatedAt ?? item.published {
                                    Text("·").font(.caption).foregroundStyle(.tertiary)
                                    Text((item.publisherPublishedAt == nil && item.updatedAt != nil ? "Updated " : "") + RelativeTime.ago(date))
                                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                                if news.isNew(item.newsDate) { NewBadge() }
                                if library.isRead(id: item.stableID, aliases: item.aliasIDs) {
                                    Text("Read").font(.caption).foregroundStyle(.tertiary)
                                }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.source).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                MobileNewsStoryMetadata(item: item, isNew: news.isNew(item.newsDate), isRead: library.isRead(id: item.stableID, aliases: item.aliasIDs))
                            }
                        }
                        Text(briefingStory?.displayTitle ?? item.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                            .fixedSize(horizontal: false, vertical: true)
                        if let reason = briefingStory?.rowReason, !reason.isEmpty {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44, alignment: .top)
                .contentShape(Rectangle())
                .multilineTextAlignment(.leading)
            }.buttonStyle(.plain)
            NewsSaveButton(library: library, item: bookmark, compact: true, iconAlignment: stacked ? .leading : .trailing)
                .buttonStyle(.plain)
        }
        .padding(.vertical, 10)
        .contextMenu {
            Button(saved ? "Remove from saved" : "Save") {
                if saved { _ = library.remove(id: bookmark.id, aliases: bookmark.aliases) }
                else { _ = library.save(bookmark) }
            }
            if let url = item.link {
                Link("Open original", destination: url)
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            } else {
                ShareLink(item: item.displayTitle) { Label("Share title", systemImage: "square.and.arrow.up") }
            }
        }
    }
}

struct MobileNewsStoryList: View {
    var items: [FeedItem]
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var briefingStories: [String: NewsBriefingStory] = [:]
    var body: some View {
        MobileNewsPanel(verticalPadding: 2) {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.stableID) { index, item in
                    if index > 0 { Divider() }
                    MobileNewsStoryRow(item: item, news: news, library: library, briefingStory: briefingStories[item.stableID])
                }
            }
        }
    }
}

struct MobileNewsModelList: View {
    var models: [ModelRelease]
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        MobileNewsPanel(verticalPadding: 2) {
            VStack(spacing: 0) {
                ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                    if index > 0 { Divider() }
                    MobileNewsModelRow(model: model, news: news, library: library)
                }
            }
        }
    }
}

struct MobileNewsModelRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var model: ModelRelease
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        let stacked = typeSize >= .xxLarge
        let bookmark = model.bookmark()
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .center, spacing: 4))
        layout {
            NewsNavigationLink { NewsModelDetail(model: model, library: library) } label: {
                HStack(alignment: .top, spacing: 10) {
                    LabMark(vendor: model.vendor, name: model.vendorName, size: 28).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.shortName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text([model.vendorName, model.contextText.map { "\($0) context" }].compactMap(\.self).joined(separator: " · "))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        if let expires = model.expires {
                            Label("Retires \(expires.formatted(date: .abbreviated, time: .omitted))", systemImage: "hourglass")
                                .font(.caption).foregroundStyle(.primary)
                        } else if NewsEditions.isRecentModel(model), news.isNew(model.newsDate) { NewBadge() }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 44).multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            NewsSaveButton(library: library, item: bookmark, compact: true, iconAlignment: stacked ? .leading : .trailing)
                .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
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
