import SwiftUI

#if os(iOS)
enum MobileNewsPalette {
    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let actionFill = Color(red: 177 / 255, green: 84 / 255, blue: 42 / 255)
    static let secondary = Color(light: (100, 100, 100), dark: (170, 170, 170))
}

struct MobileNewsPanel<Content: View>: View {
    var verticalPadding: CGFloat = 16
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, verticalPadding)
            .background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: 18))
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
                }.font(.subheadline).foregroundStyle(MobileNewsPalette.secondary).frame(minHeight: 44)
            }.accessibilityLabel("\(filterName): \(filter)")
        }
    }
}

struct MobileNewsSourceMark: View {
    var sourceID: String? = nil
    var name: String
    var size: CGFloat = 36
    private var source: FeedSource? {
        (FeedSource.catalog + NewsStatusSource.catalog + NewsVoice.catalog.compactMap(\.feed)).first {
            $0.id == sourceID || $0.name == name
        }
    }
    var body: some View {
        Group {
            if let provider = source?.provider {
                ProviderMark(provider: provider, size: size)
            } else if let vendor = ModelFeed.vendorNames.first(where: { $0.value.caseInsensitiveCompare(name) == .orderedSame })?.key {
                LabMark(vendor: vendor, name: name, size: size)
            } else if name == "SpaceXAI" {
                LabMark(vendor: "x-ai", name: name, size: size)
            } else {
                MonogramMark(text: String(name.prefix(1)).uppercased(), tint: TokenroomTokens.newsMonogramTint, size: size)
            }
        }.accessibilityHidden(true)
    }
}

struct MobileNewsSectionHeading<Destination: View>: View {
    var title: String
    @ViewBuilder var destination: () -> Destination
    var body: some View {
        NewsShelf(title: title, destination: destination)
    }
}

struct MobileNewsStoryActions: View {
    var item: FeedItem
    @Bindable var library: NewsLibrary
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            NewsSaveButton(library: library, item: item.bookmark(), compact: true)
            Menu {
                if let url = item.link {
                    Link("Open original", destination: url)
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                } else {
                    ShareLink(item: item.displayTitle) { Label("Share title", systemImage: "square.and.arrow.up") }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 16)).frame(width: 44, height: 44)
            }.accessibilityLabel("More actions for \(item.displayTitle)")
        }.buttonStyle(.plain).foregroundStyle(MobileNewsPalette.secondary)
    }
}

struct MobileNewsStoryMetadata: View {
    var item: FeedItem
    var isNew: Bool
    var isRead: Bool
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { metadata }
            VStack(alignment: .leading, spacing: 4) { metadata }
        }.font(.caption).foregroundStyle(MobileNewsPalette.secondary)
    }
    @ViewBuilder private var metadata: some View {
        if let date = item.publisherPublishedAt ?? item.updatedAt ?? item.published {
            Text((item.publisherPublishedAt == nil && item.updatedAt != nil ? "Updated " : "") + RelativeTime.ago(date))
        }
        if isNew { NewBadge() }
        if isRead { Text("Read") }
    }
}

struct MobileNewsHero: View {
    var item: FeedItem
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var headlineSize = 23.0
    var body: some View {
        MobileNewsPanel {
            byline.frame(maxWidth: .infinity, alignment: .leading)
            NewsNavigationLink { NewsStoryDetail(item: item, library: library) } label: {
                Text(item.displayTitle)
                    .font(.system(size: headlineSize, weight: .semibold, design: .serif))
                    .lineSpacing(2)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !typeSize.isAccessibilitySize { heroExcerpt }
            heroActions
            if typeSize.isAccessibilitySize { heroExcerpt }
        }
    }
    @ViewBuilder private var heroExcerpt: some View {
        if let excerpt = item.displayExcerpt, !excerpt.isEmpty {
            Text(excerpt).font(.subheadline).foregroundStyle(MobileNewsPalette.secondary)
                .lineSpacing(2)
                .lineLimit(typeSize.isAccessibilitySize ? 4 : 3)
        }
    }
    private var byline: some View {
        HStack(alignment: .center, spacing: 10) {
            MobileNewsSourceMark(sourceID: item.sourceID, name: item.source, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.source).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    Text("·").font(.caption).foregroundStyle(MobileNewsPalette.secondary)
                    Text((item.kind ?? .officialAnnouncement).label).font(.caption).foregroundStyle(MobileNewsPalette.secondary)
                }
                MobileNewsStoryMetadata(item: item, isNew: news.isNew(item.newsDate), isRead: library.isRead(id: item.stableID, aliases: item.aliasIDs))
            }
        }
    }
    private var heroActions: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
        return layout {
            readAction
            if typeSize < .xxLarge { Spacer(minLength: 0) }
            NewsSaveButton(library: library, item: item.bookmark(), compact: true).padding(typeSize >= .xxLarge ? .leading : .trailing, -12)
        }
    }
    private var readAction: some View {
        NewsNavigationLink { NewsStoryDetail(item: item, library: library) } label: {
            HStack(spacing: 8) { Text("Read article"); Image(systemName: "arrow.right") }.font(.subheadline.weight(.semibold))
                .frame(minHeight: 44).padding(.horizontal, 16)
                .foregroundStyle(.white).background(MobileNewsPalette.actionFill, in: Capsule())
        }.buttonStyle(.plain)
    }
}

struct MobileNewsStoryRow: View {
    var item: FeedItem
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let stacked = typeSize >= .xxLarge
        VStack(alignment: .leading, spacing: 2) {
            NewsNavigationLink { NewsStoryDetail(item: item, library: library) } label: {
                HStack(alignment: .top, spacing: 10) {
                    MobileNewsSourceMark(sourceID: item.sourceID, name: item.source, size: 32)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.source + " · " + (item.kind ?? .officialAnnouncement).label)
                            .font(.caption).foregroundStyle(MobileNewsPalette.secondary)
                        Text(item.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 3).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 44, alignment: .top).contentShape(Rectangle()).multilineTextAlignment(.leading)
            }.buttonStyle(.plain)
            let footerLayout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
            footerLayout {
                MobileNewsStoryMetadata(item: item, isNew: news.isNew(item.newsDate), isRead: library.isRead(id: item.stableID, aliases: item.aliasIDs))
                if !stacked { Spacer(minLength: 4) }
                MobileNewsStoryActions(item: item, library: library)
            }
            .padding(.leading, stacked ? 0 : 42)
            .padding(.trailing, stacked ? 0 : -12)
        }
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

struct MobileNewsStoryList: View {
    var items: [FeedItem]
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        MobileNewsPanel(verticalPadding: 2) {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.stableID) { index, item in
                    if index > 0 { Divider() }
                    MobileNewsStoryRow(item: item, news: news, library: library)
                }
            }
        }
    }
}

struct MobileNewsModelCard: View {
    var model: ModelRelease
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var body: some View {
        MobileNewsPanel(verticalPadding: 2) { MobileNewsModelRow(model: model, news: news, library: library) }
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
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 4))
        layout {
            NewsNavigationLink { NewsModelDetail(model: model, library: library) } label: {
                HStack(alignment: .top, spacing: 10) {
                    LabMark(vendor: model.vendor, name: model.vendorName, size: 32).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.shortName).font(.system(.subheadline, design: .serif, weight: .semibold)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        Text([model.vendorName, model.contextText.map { "\($0) context" }].compactMap(\.self).joined(separator: " · "))
                            .font(.caption).foregroundStyle(MobileNewsPalette.secondary)
                        if let expires = model.expires {
                            Label("Retires \(expires.formatted(date: .abbreviated, time: .omitted))", systemImage: "hourglass")
                                .font(.caption).foregroundStyle(.primary)
                        } else if NewsEditions.isRecentModel(model), news.isNew(model.newsDate) { NewBadge() }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 44).multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            NewsSaveButton(library: library, item: model.bookmark(), compact: true).buttonStyle(.plain).padding(.trailing, -14)
        }.padding(.vertical, 8)
    }
}
#endif
