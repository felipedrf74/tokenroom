import SwiftUI

#if os(iOS) || os(macOS)
extension EnvironmentValues {
    @Entry var newsActionsRevealed = true
}

struct NewsFollowToggleStyle: ToggleStyle {
    var showsLabel = true
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                if showsLabel { configuration.label.frame(maxWidth: .infinity, alignment: .leading) }
                Image(systemName: configuration.isOn ? "checkmark" : "plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(configuration.isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(NewsControlMetrics.secondaryText))
                    .frame(width: NewsControlMetrics.minimumHeight == 44 ? 44 : 24, height: NewsControlMetrics.minimumHeight, alignment: NewsControlMetrics.minimumHeight == 44 ? .trailing : .center)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

enum NewsControlMetrics {
    static var secondaryText: Color { .secondary }
    static var minimumHeight: CGFloat {
        #if os(macOS)
        24
        #else
        44
        #endif
    }
}

struct NewsSourceMark: View {
    var sourceID: String? = nil
    var name: String
    var size: CGFloat = 32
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

extension View {
    @ViewBuilder func newsReaderCanvas() -> some View {
        #if os(iOS)
        self.background(MobileNewsPalette.canvas)
        #else
        self
        #endif
    }
    @ViewBuilder func newsArticleBodyFont() -> some View {
        #if os(iOS)
        self.font(.body)
        #else
        self.font(.system(size: 15))
        #endif
    }
    @ViewBuilder func newsDetailLayout() -> some View {
        #if os(macOS)
        self.frame(maxWidth: 720, alignment: .leading).padding(32).frame(maxWidth: .infinity)
        #else
        self.padding(16).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
    }
}

struct NewsShelf<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var title: String
    @ViewBuilder var destination: () -> Content
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        layout {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if !typeSize.isAccessibilitySize { Spacer() }
            NewsNavigationLink(destination: destination) {
                Text("See all").font(.subheadline).foregroundStyle(NewsControlMetrics.secondaryText).frame(minHeight: NewsControlMetrics.minimumHeight)
            }
                .accessibilityLabel("See all \(title)")
        }
    }
}

struct NewsSaveButton: View {
    @Bindable var library: NewsLibrary
    var item: NewsBookmark
    var compact = false
    var pill = false
    var iconAlignment: Alignment = .center
    @State private var undo = NewsRemovalUndo()
    @State private var actionProblem: String?
    @State private var showsProblem = false
    @Environment(\.newsActionsRevealed) private var revealed
    @FocusState private var isFocused: Bool
    private var saved: Bool { library.isSaved(id: item.id, aliases: item.aliases) }
    private var layout: AnyLayout {
        #if os(iOS)
        compact ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(alignment: .leading))
        #else
        AnyLayout(VStackLayout(alignment: .leading))
        #endif
    }
    var body: some View {
        layout {
            Button {
                let succeeded = saved ? undo.remove(id: item.id, aliases: item.aliases, from: library) : undo.save(item, in: library)
                actionProblem = succeeded ? nil : library.problem
            } label: {
                saveLabel.frame(minHeight: compact || NewsControlMetrics.minimumHeight == 44 ? NewsControlMetrics.minimumHeight : nil)
                    .opacity(!compact || saved || revealed || isFocused ? 1 : 0.55)
            }.focused($isFocused)
                .accessibilityLabel(!saved ? "Save \(item.title)" : "Remove \(item.title) from saved")
                .help(!saved ? "Save \(item.title)" : "Remove \(item.title) from saved")
            if let removed = undo.item {
                Button {
                    actionProblem = undo.restore(in: library) ? nil : library.problem
                } label: {
                    #if os(iOS)
                    if compact { Image(systemName: "arrow.uturn.backward").font(.system(size: 18)).frame(width: 44, height: 44) }
                    else { Text("Undo removal") }
                    #else
                    Text("Undo removal")
                    #endif
                }.frame(minHeight: NewsControlMetrics.minimumHeight).accessibilityLabel("Undo removal of \(removed.title)")
            }
            if let problem = library.loadProblem ?? actionProblem {
                #if os(iOS)
                if compact {
                    Button { showsProblem = true } label: { Image(systemName: "exclamationmark.circle").font(.system(size: 18)).frame(width: 44, height: 44) }
                        .accessibilityLabel(problem + ". Show details")
                } else { Text(problem).font(.footnote).foregroundStyle(NewsControlMetrics.secondaryText) }
                #else
                Text(problem).font(.footnote).foregroundStyle(NewsControlMetrics.secondaryText)
                #endif
            }
        }.alert("Couldn't update Saved", isPresented: $showsProblem) {
            Button("OK", role: .cancel) {}
        } message: { Text(library.loadProblem ?? actionProblem ?? "Try again.") }
        .onChange(of: library.problem) { _, problem in
            if problem == nil { actionProblem = nil }
        }
    }
    @ViewBuilder private var saveLabel: some View {
        #if os(macOS)
        if compact {
            Image(systemName: !saved ? "bookmark" : "bookmark.fill")
                .font(.system(size: 14)).frame(width: 22)
                .foregroundStyle(saved ? AnyShapeStyle(.primary) : AnyShapeStyle(NewsControlMetrics.secondaryText))
        } else if pill {
            HStack(spacing: 5) {
                Image(systemName: !saved ? "bookmark" : "bookmark.fill")
                    .font(.system(size: 12, weight: .medium))
                Text(!saved ? "Save" : "Saved")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.75))
        } else {
            Label(!saved ? "Save" : "Saved", systemImage: !saved ? "bookmark" : "bookmark.fill")
        }
        #else
        if compact {
            Image(systemName: !saved ? "bookmark" : "bookmark.fill")
                .font(.system(size: 16))
                .frame(width: 44, height: 44, alignment: iconAlignment)
                .contentShape(Rectangle())
                .foregroundStyle(saved ? AnyShapeStyle(.primary) : AnyShapeStyle(NewsControlMetrics.secondaryText))
        } else {
            Label(!saved ? "Save" : "Saved", systemImage: !saved ? "bookmark" : "bookmark.fill")
        }
        #endif
    }
}

struct NewsDetailCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(cardPadding)
            .background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .overlay {
                #if os(macOS)
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5)
                #endif
            }
    }
    private var cardPadding: CGFloat {
        #if os(macOS)
        14
        #else
        16
        #endif
    }
    private var cardRadius: CGFloat {
        #if os(macOS)
        12
        #else
        16
        #endif
    }
}

struct NewsDetailRow: View {
    var label: String
    var value: String
    var monospaced = false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(NewsControlMetrics.secondaryText)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Text(value)
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

struct NewsStoryDetail: View {
    var item: FeedItem
    @Bindable var library: NewsLibrary
    var cluster: NewsStoryCluster? = nil
    var reason: String? = nil
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    NewsSourceMark(sourceID: item.sourceID, name: item.source, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.source).font(.subheadline.weight(.semibold))
                        Text([(item.kind ?? .officialAnnouncement).label, item.link?.host()].compactMap(\.self).joined(separator: " · "))
                            .font(.caption).foregroundStyle(NewsControlMetrics.secondaryText)
                    }
                }
                Text(cluster?.displayTitle ?? item.displayTitle)
                    .font(.system(.largeTitle, design: .serif, weight: .bold))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let reason, !reason.isEmpty {
                    Text(reason).font(.caption).foregroundStyle(NewsControlMetrics.secondaryText)
                }
                NewsDates(published: item.publisherPublishedAt, updated: item.updatedAt)
                if let excerpt = item.displayExcerpt {
                    Divider().opacity(0.5)
                    Text(excerpt)
                        .newsArticleBodyFont()
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: 580, alignment: .leading)
                }
                NewsDetailActions(library: library, item: item.bookmark(), openLabel: "Open original", showsHost: false)
                    .padding(.top, 2)
                if let cluster, cluster.members.count > 1 {
                    clusterDetails(cluster)
                }
                if item.kind == .officialStatus {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Provider report. Your experience may differ. Only updates observed by this device are shown.")
                            .font(.footnote)
                            .foregroundStyle(NewsControlMetrics.secondaryText)
                        let updates = item.observedUpdates ?? []
                        if !updates.isEmpty {
                            NewsDetailCard {
                                ForEach(Array(updates.enumerated()), id: \.offset) { index, update in
                                    if index > 0 { Divider() }
                                    VStack(alignment: .leading, spacing: 4) {
                                        if let date = update.date {
                                            Text(date, format: .dateTime)
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(NewsControlMetrics.secondaryText)
                                        }
                                        if let excerpt = update.excerpt {
                                            Text(excerpt).font(.subheadline).textSelection(.enabled)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Source · \(item.source)\(item.link?.host().map { " (\($0))" } ?? "")")
                    if let other = item.alsoIn { Text("Also reported in \(other)") }
                    Text("Public feed metadata. Open original loads the publisher's page in your browser.")
                }
                .font(.caption)
                .foregroundStyle(NewsControlMetrics.secondaryText)
            }.newsDetailLayout()
        }.newsReaderCanvas().navigationTitle("Story")
            .onAppear {
                if let cluster, cluster.members.count > 1 {
                    library.markAllRead(cluster.members)
                } else {
                    library.markRead(id: item.stableID, aliases: item.aliasIDs)
                }
            }
    }

    @ViewBuilder private func clusterDetails(_ cluster: NewsStoryCluster) -> some View {
        switch cluster.shape {
        case .multiComponentStatus(let components):
            if !components.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Affected components (\(components.count))")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    NewsDetailCard {
                        ForEach(Array(components.enumerated()), id: \.offset) { index, component in
                            if index > 0 { Divider() }
                            Text(component)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }
        case .patchRun:
            VStack(alignment: .leading, spacing: 8) {
                Text("Included patches (\(cluster.members.count))")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                NewsDetailCard {
                    ForEach(Array(cluster.members.enumerated()), id: \.element.stableID) { index, member in
                        if index > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(member.displayTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 4)
                                if let date = member.publisherPublishedAt ?? member.updatedAt ?? member.published {
                                    Text(RelativeTime.ago(date))
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(NewsControlMetrics.secondaryText)
                                }
                            }
                            if let excerpt = member.displayExcerpt {
                                Text(excerpt)
                                    .font(.footnote)
                                    .foregroundStyle(NewsControlMetrics.secondaryText)
                                    .lineLimit(3)
                            }
                            if let url = member.link {
                                Link("Open release", destination: url)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(TokenroomTokens.newsAction)
                                    .frame(minHeight: NewsControlMetrics.minimumHeight, alignment: .leading)
                            }
                        }
                    }
                }
            }
        case .crossSource:
            let related = cluster.members.filter { $0.stableID != item.stableID }
            if !related.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Related coverage (\(related.count))")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    NewsDetailCard {
                        ForEach(Array(related.enumerated()), id: \.element.stableID) { index, member in
                            if index > 0 { Divider() }
                            HStack(alignment: .top, spacing: 10) {
                                NewsSourceMark(sourceID: member.sourceID, name: member.source, size: 24)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(member.source)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(NewsControlMetrics.secondaryText)
                                        if let date = member.publisherPublishedAt ?? member.updatedAt ?? member.published {
                                            Text("·").font(.caption).foregroundStyle(.tertiary)
                                            Text(RelativeTime.ago(date))
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(NewsControlMetrics.secondaryText)
                                        }
                                    }
                                    Text(member.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let url = member.link {
                                        Link("Open original", destination: url)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(TokenroomTokens.newsAction)
                                            .frame(minHeight: NewsControlMetrics.minimumHeight, alignment: .leading)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                NewsSaveButton(library: library, item: member.bookmark(), compact: true, iconAlignment: .trailing)
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        case .single:
            EmptyView()
        }
    }
}

struct NewsDates: View {
    var published: Date?
    var updated: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let published { Text("Published \(published.formatted(date: .abbreviated, time: .shortened))") }
            else { Text("Publication date not supplied") }
            if let updated { Text("Updated \(updated.formatted(date: .abbreviated, time: .shortened))") }
        }.font(.footnote).monospacedDigit().foregroundStyle(NewsControlMetrics.secondaryText)
    }
}

struct NewsDetailActions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var library: NewsLibrary
    var item: NewsBookmark
    var openLabel = "Open original"
    var showsHost = true
    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let url = item.url {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            Text(openLabel)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(TokenroomTokens.newsActionFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 30)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .overlay(Capsule().strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share \(item.title)").help("Share")
                } else {
                    ShareLink(item: item.title) {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 12, weight: .medium))
                            Text("Share title")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .overlay(Capsule().strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    Text("Original link not supplied").font(.caption).foregroundStyle(NewsControlMetrics.secondaryText)
                }
                NewsSaveButton(library: library, item: item, pill: true)
                    .buttonStyle(.plain)
            }
            if showsHost, let url = item.url { Text(url.host ?? url.absoluteString).font(.caption).foregroundStyle(NewsControlMetrics.secondaryText) }
        }.controlSize(.regular)
        #else
        VStack(alignment: .leading, spacing: 12) {
            if let url = item.url {
                Link(destination: url) {
                    HStack(spacing: 8) {
                        Text(openLabel)
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .padding(.horizontal, 16)
                    .foregroundStyle(.white)
                    .background(TokenroomTokens.newsActionFill, in: Capsule())
                }.buttonStyle(.plain)
                if showsHost { Text(url.host ?? url.absoluteString).font(.footnote).foregroundStyle(NewsControlMetrics.secondaryText) }
            }
            let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout { saveAndShare }
            if item.url == nil { Text("The publisher did not supply an original link.").font(.footnote).foregroundStyle(NewsControlMetrics.secondaryText) }
        }
        #endif
    }
    #if os(iOS)
    @ViewBuilder private var saveAndShare: some View {
        NewsSaveButton(library: library, item: item)
        if let url = item.url {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up").frame(minHeight: 44) }.accessibilityLabel("Share \(item.title)")
        } else {
            ShareLink(item: item.title) { Label("Share title", systemImage: "square.and.arrow.up").frame(minHeight: 44) }
        }
    }
    #endif
}

struct NewsModelDetail: View {
    var model: ModelRelease
    @Bindable var library: NewsLibrary
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    LabMark(vendor: model.vendor, name: model.vendorName, size: 36).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.vendorName).font(.subheadline.weight(.semibold))
                        Text("Model release").font(.caption).foregroundStyle(NewsControlMetrics.secondaryText)
                    }
                }
                Text(model.shortName)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                NewsDates(published: model.created, updated: nil)
                NewsDetailActions(library: library, item: model.bookmark(), showsHost: false)
                NewsDetailCard {
                    if let context = model.contextText {
                        NewsDetailRow(label: "Context window", value: context, monospaced: true)
                    }
                    if let price = model.promptPrice {
                        if model.contextText != nil { Divider() }
                        NewsDetailRow(label: "Input", value: price == 0 ? "Free" : "\(ModelPrice.text(price)) per million tokens", monospaced: true)
                    }
                    if let price = model.completionPrice {
                        if model.contextText != nil || model.promptPrice != nil { Divider() }
                        NewsDetailRow(label: "Output", value: price == 0 ? "Free" : "\(ModelPrice.text(price)) per million tokens", monospaced: true)
                    }
                    if let expires = model.expires {
                        if model.contextText != nil || model.promptPrice != nil || model.completionPrice != nil { Divider() }
                        NewsDetailRow(label: "Retires", value: expires.formatted(date: .abbreviated, time: .omitted))
                    }
                    if model.contextText == nil, model.promptPrice == nil, model.completionPrice == nil, model.expires == nil {
                        NewsDetailRow(label: "Catalog", value: "OpenRouter")
                    }
                }
                Text("From OpenRouter's public model catalog.").font(.caption).foregroundStyle(NewsControlMetrics.secondaryText)
            }.newsDetailLayout()
        }.newsReaderCanvas().navigationTitle("Model").onAppear { library.markRead(id: "model|" + model.id) }
    }
}

struct NewsSavedDetail: View {
    var item: NewsBookmark
    @Bindable var library: NewsLibrary
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    if item.kind == .skill {
                        SkillIconBadge(size: 36)
                    } else {
                        NewsSourceMark(name: item.publisher, size: 36)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.publisher).font(.subheadline.weight(.semibold))
                        Text(item.kind.rawValue.capitalized).font(.caption).foregroundStyle(NewsControlMetrics.secondaryText)
                    }
                }
                if item.kind == .story {
                    Text(item.title)
                        .font(.system(.largeTitle, design: .serif, weight: .bold))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Text(item.title)
                        .font(.title2.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                NewsDates(published: item.publishedAt, updated: item.updatedAt)
                if let summary = item.summary, !summary.isEmpty {
                    Divider().opacity(0.5)
                    Text(summary)
                        .newsArticleBodyFont()
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: 580, alignment: .leading)
                }
                NewsDetailActions(library: library, item: item, openLabel: item.kind == .skill ? "Open on ClawHub" : "Open original", showsHost: false)
                if let skill = item.skill {
                    NewsDetailCard {
                        NewsDetailRow(label: "Identifier", value: "\(skill.owner)/\(skill.slug)", monospaced: true)
                        Divider()
                        NewsDetailRow(label: "Version", value: skill.version ?? "Not specified", monospaced: skill.version != nil)
                        if let ranking = skill.ranking {
                            Divider()
                            NewsDetailRow(label: "Saved from", value: ranking)
                        }
                        if let date = skill.checkedAt {
                            Divider()
                            NewsDetailRow(label: "Ranking checked", value: date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                        }
                        Divider()
                        NewsDetailRow(label: "Declared requirements", value: skill.requirements.isEmpty ? "Not specified" : skill.requirements.joined(separator: ", "))
                    }
                }
                Divider().opacity(0.5)
                Text("Saved on this device \(item.savedAt.formatted(date: .abbreviated, time: .omitted)). Original content requires a connection.")
                    .font(.caption)
                    .foregroundStyle(NewsControlMetrics.secondaryText)
            }.newsDetailLayout()
        }.newsReaderCanvas().navigationTitle("Saved item").onAppear { library.markRead(id: item.id, aliases: item.aliases) }
    }
}

struct NewsSourceDetail: View {
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var source: FeedSource
    @State private var query = ""
    var items: [FeedItem] { NewsDiscovery.stories(news.allAnnouncements, source: source, query: query) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    NewsSourceMark(sourceID: source.id, name: source.name, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                        Text(source.kind.label).font(.caption).foregroundStyle(NewsControlMetrics.secondaryText)
                    }
                }
                Toggle("Follow in Tokenroom", isOn: followBinding).frame(minHeight: NewsControlMetrics.minimumHeight).tint(TokenroomTokens.control)
                NewsSourceHealth(news: news, source: source)
                Link("Open source feed", destination: source.url).frame(minHeight: NewsControlMetrics.minimumHeight)
                Text(source.kind == .commentary ? "Articles from this publisher's public feed. These are not X posts." : "Updates supplied by this official source.").font(.footnote).foregroundStyle(NewsControlMetrics.secondaryText)
                let stories = items
                if stories.isEmpty, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                #if os(iOS)
                if !stories.isEmpty { MobileNewsStoryList(items: stories, news: news, library: library) }
                #else
                if !stories.isEmpty { MacNewsStoryList(items: stories, news: news, library: library) }
                #endif
            }.newsDetailLayout()
        }.newsReaderCanvas().navigationTitle(source.name)
        .onChange(of: source.id) { _, _ in query = "" }
        #if os(macOS)
        .searchable(text: $query, placement: .toolbar, prompt: "Search this source")
        #else
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search this source")
        #endif
    }
    private var followBinding: Binding<Bool> {
        Binding(get: { news.isFollowing(source) }, set: { news.setFollowing(source, $0) })
    }
}

struct NewsSourceHealth: View {
    @Bindable var news: NewsStore
    var source: FeedSource
    var showsCaption = true
    var body: some View {
        let health = news.sourceHealth(for: source)
        let isEmpty = health.sourceCount > 0 && health.uncheckedCount == 0 && health.sourceIDs.allSatisfy { news.cache.items[$0]?.isEmpty == true }
        if showsCaption || health.problem != nil || isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if showsCaption { Text(health.detailCaption()) }
                if let problem = health.problem {
                    let hasPreviousArticles = health.sourceIDs.contains { !(news.cache.items[$0] ?? []).isEmpty }
                    Text(problem + (hasPreviousArticles ? " Previous articles remain available." : ""))
                    Button(health.retryIDs.count > 1 ? "Retry failed sources" : "Retry source") {
                        Task { await news.retrySources(health.retryIDs, waitsForFollowUp: true) }
                    }.frame(minHeight: NewsControlMetrics.minimumHeight)
                } else if isEmpty {
                    Text("No articles in the latest feeds.")
                }
            }.font(.footnote).foregroundStyle(NewsControlMetrics.secondaryText)
        }
    }
}
#endif
