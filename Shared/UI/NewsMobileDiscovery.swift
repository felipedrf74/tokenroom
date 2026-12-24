import SwiftUI

#if os(iOS)
struct MobileNewsFollowing: View {
    @State private var group: NewsFollowingGroup = .all
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var query = ""
    var suggestedProviders: Set<String> = []
    private var results: NewsFollowingResults { NewsFollowingResults(vendorChoices: news.vendorChoices, query: query) }
    var body: some View {
        let filtered = results
        VStack(alignment: .leading, spacing: 12) {
            MobileNewsPageHeading(title: "Your sources", filterName: "Source group", filter: group.mobileLabel) {
                Picker("Source group", selection: $group) {
                    ForEach(NewsFollowingGroup.allCases, id: \.self) { Text($0.mobileLabel).tag($0) }
                }.pickerStyle(.inline).labelsHidden()
            }
            if !filtered.hasMatches(in: group) { ContentUnavailableView.search(text: query) }
            if query.isEmpty, !news.newSources.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                    layout {
                        heading("New sources").frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss") { news.dismissNewSources() }
                            .buttonStyle(.plain).font(.subheadline).fontWeight(.medium).foregroundStyle(TokenroomTokens.newsAction).frame(minHeight: 44)
                            .accessibilityLabel("Dismiss new sources")
                    }
                    Text("Added in this update. None is followed until you turn it on.").font(.footnote).foregroundStyle(.secondary)
                    rows(news.newSources) { sourceRow($0) }
                }
            }
            if group == .all || group == .tools {
                if !filtered.tools.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                        layout {
                            heading("Tools").frame(maxWidth: .infinity, alignment: .leading)
                            if !suggestedProviders.isEmpty, query.isEmpty {
                                Button("Add the tools I use") {
                                    news.followedSources.formUnion(NewsFollowingResults.suggestedSourceIDs(for: suggestedProviders))
                                }.buttonStyle(.plain).font(.subheadline).fontWeight(.medium).foregroundStyle(TokenroomTokens.newsAction).frame(minHeight: 44)
                            }
                        }
                        rows(filtered.tools) { sourceRow($0) }
                    }
                }
                if !filtered.labs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        heading("Model labs")
                        rows(filtered.labs) { lab in
                            Toggle(isOn: Binding(get: { news.followedVendors.contains(lab.id) }, set: { on in
                                if on { news.followedVendors.insert(lab.id) } else { news.followedVendors.remove(lab.id) }
                            })) {
                                HStack(spacing: 10) {
                                    LabMark(vendor: lab.id, name: lab.name, size: 30).accessibilityHidden(true)
                                    Text(lab.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                }
                            }.toggleStyle(NewsFollowToggleStyle()).padding(.vertical, 2).accessibilityLabel("Follow \(lab.name) models")
                        }
                    }.padding(.top, 4)
                }
            }
            if (group == .all || group == .voices), !filtered.voices.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        heading("Curated voices")
                        Text("Public articles, with links to each X profile or website. A follow here stays in Tokenroom.").font(.footnote).foregroundStyle(.secondary)
                    }
                    rows(filtered.voices) { voiceRow($0) }
                }.padding(.top, 8)
            }
            if (group == .all || group == .voices), !filtered.discussion.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        heading("Discussion & industry")
                        Text("What the industry is reading and releasing. Public feeds, checked every few hours.").font(.footnote).foregroundStyle(.secondary)
                    }
                    rows(filtered.discussion) { voiceRow($0) }
                }.padding(.top, 8)
            }
            if (group == .all || group == .status), !filtered.statuses.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        heading("Provider status")
                        Text("Opt-in provider reports. Personal resets stay in Usage.").font(.footnote).foregroundStyle(.secondary)
                    }
                    rows(filtered.statuses) { sourceRow($0) }
                }.padding(.top, 8)
            }
        }
    }
    private func rows<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        MobileNewsPanel(verticalPadding: 2) {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    row(item)
                }
            }
        }
    }
    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }
    private func rowTitle(_ name: String) -> some View {
        Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
    }
    private func sourceRow(_ source: FeedSource) -> some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .center, spacing: 4))
        let health = news.sources.contains(where: { $0.id == source.id }) ? news.sourceHealth(for: source) : nil
        return VStack(alignment: .leading, spacing: 4) {
            layout {
                NewsNavigationLink { NewsSourceDetail(news: news, library: library, source: source) } label: {
                    HStack(spacing: 10) {
                        NewsSourceMark(sourceID: source.id, name: source.name, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            rowTitle(source.name)
                            if let caption = health?.followingCaption {
                                Text(caption).font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Toggle("Follow \(source.name)", isOn: Binding(get: { news.isFollowing(source) }, set: { on in news.setFollowing(source, on) }))
                    .toggleStyle(NewsFollowToggleStyle(showsLabel: false)).accessibilityLabel("Follow \(source.name)")
            }
            if health != nil { NewsSourceHealth(news: news, source: source, showsCaption: false).padding(.leading, 40).padding(.bottom, 4) }
        }.padding(.vertical, 2)
    }
    private func voiceRow(_ voice: NewsVoice) -> some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .center, spacing: 4))
        return layout {
            NewsNavigationLink { NewsVoiceDetail(voice: voice, news: news, library: library) } label: {
                HStack(spacing: 10) {
                    MonogramMark(text: NewsFollowingResults.initials(for: voice.name), tint: TokenroomTokens.newsMonogramTint, size: 30).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        rowTitle(voice.name)
                        Text(voice.listCaption).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Toggle("Follow \(voice.name)", isOn: Binding(get: { news.followedVoices.contains(voice.id) }, set: { on in
                if on { news.followedVoices.insert(voice.id) } else { news.followedVoices.remove(voice.id) }
            })).toggleStyle(NewsFollowToggleStyle(showsLabel: false)).accessibilityLabel("Follow \(voice.name)")
        }.padding(.vertical, 2)
    }
}

struct MobileNewsSkillsShelf: View {
    @Bindable var skills: SkillsStore
    @Bindable var library: NewsLibrary
    var query = ""
    var suggestedProviders: Set<String> = []
    @State private var selectedCategory: SkillCategory? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    private var activeCategory: SkillCategory? { SkillFormatting.validCategory(selectedCategory, in: skills) }
    private var matching: [CuratedSkill] { SkillFormatting.filteredRows(in: skills, category: selectedCategory, query: query) }
    private var selectedSort: Binding<SkillShelf> {
        Binding(get: { skills.shelf }, set: { value in Task { await skills.show(value) } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                MobileNewsPageHeading(title: "Skills", filterName: "Skill list", filter: skills.shelf.label) {
                    Picker("Skill list", selection: selectedSort) {
                        ForEach(SkillShelf.all) { Text($0.label).tag($0) }
                    }.pickerStyle(.inline).labelsHidden()
                }
                Text(SkillFeed.communityNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if skills.shelf == .curated, skills.curated.categories.count > 1 {
                SkillCategoryFilterBar(categories: skills.curated.categories, selected: $selectedCategory)
            }
            if skills.isShelfRefreshing { ProgressView("Checking skills…") }
            if matching.isEmpty, !skills.isShelfRefreshing {
                emptyOrErrorState
            } else {
                if let problem = skills.shelfProblem {
                    MobileNewsPanel(verticalPadding: 12) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(TokenroomTokens.accentText)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(problem).font(.footnote).foregroundStyle(.primary)
                                if let retry = skills.shelfRetryAt {
                                    Text("Retry after \(retry.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            Button("Retry") { Task { await skills.show(skills.shelf, force: true) } }
                                .font(.footnote.weight(.medium))
                                .frame(minHeight: 44)
                                .disabled(skills.isShelfRefreshing)
                        }
                    }
                }
                MobileNewsPanel(verticalPadding: 2) {
                    VStack(spacing: 0) {
                        ForEach(Array(matching.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider() }
                            skillRow(item)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(skills.shelf.explanation + " Counts are lifetime totals.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link(destination: URL(string: "https://skills.sh")!) { NewsLinkLabel(title: "Explore skills.sh", symbol: "arrow.up.right") }
            }
            .padding(.top, 4)
        }
        .task {
            skills.connected = Set(suggestedProviders.compactMap(Provider.init(rawValue:)))
            await skills.show(skills.shelf)
        }
        .onChange(of: suggestedProviders) { _, ids in skills.connected = Set(ids.compactMap(Provider.init(rawValue:))) }
        .onChange(of: skills.shelf) { _, _ in selectedCategory = nil }
    }

    @ViewBuilder private var emptyOrErrorState: some View {
        if let problem = skills.shelfProblem {
            let detail = skills.shelfRetryAt.map { "\(problem) Retry after \($0.formatted(date: .omitted, time: .shortened))." } ?? problem
            ContentUnavailableView {
                Label("Couldn't load skills", systemImage: "exclamationmark.triangle")
            } description: {
                Text(detail)
            } actions: {
                Button("Retry") { Task { await skills.show(skills.shelf, force: true) } }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .disabled(skills.isShelfRefreshing)
            }
        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: query)
        } else if let category = activeCategory {
            ContentUnavailableView {
                Label("No skills in \(category.label)", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Show all categories or choose another list.")
            } actions: {
                Button("Show all categories") { selectedCategory = nil }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
        } else {
            let successfullyEmpty = skills.shelfCheckedAt != nil
            ContentUnavailableView(successfullyEmpty ? "No skills in this list" : "No skills loaded", systemImage: "puzzlepiece.extension",
                                   description: Text(successfullyEmpty ? "Choose another list or check again later." : "Try again when ClawHub is available."))
        }
    }

    private func skillRow(_ row: CuratedSkill) -> some View {
        let item = row.listing
        let stacked = typeSize >= .xxLarge
        let bookmark = item.bookmark(shelf: skills.shelf, checkedAt: skills.shelfCheckedAt)
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
        return layout {
            NewsNavigationLink {
                SkillListingDetail(item: item, shelf: skills.shelf, pick: row.pick(on: skills.shelf), checkedAt: skills.shelfCheckedAt, library: library)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    if skills.shelf != .curated, let rank = item.sourceRank, !stacked {
                        Text("#\(rank)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 26, alignment: .leading)
                            .padding(.top, 2)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if skills.shelf != .curated, let rank = item.sourceRank, stacked {
                                    Text("#\(rank)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Text(item.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text(item.owner).font(.caption).foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                if skills.shelf != .curated, let rank = item.sourceRank, stacked {
                                    Text("#\(rank)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Text(item.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                                Text(item.owner).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let summary = item.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !row.why.isEmpty {
                            Text(row.why)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        }
                        if let metrics = SkillFormatting.metricsSummary(for: item, similarCount: row.similar.count) {
                            Text(metrics)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.top, 1)
                                .accessibilityLabel(SkillFormatting.metricsAccessibilityLabel(for: item, similarCount: row.similar.count))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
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
            Link("Open on ClawHub", destination: item.canonicalURL)
            ShareLink(item: item.canonicalURL) { Label("Share", systemImage: "square.and.arrow.up") }
        }
    }
}

struct MobileNewsSavedList: View {
    @Bindable var library: NewsLibrary
    var query = ""
    @State private var kind: NewsBookmark.Kind?
    @State private var undo = NewsRemovalUndo()
    @Environment(\.dynamicTypeSize) private var typeSize
    private var items: [NewsBookmark] {
        library.saved.filter { (kind == nil || $0.kind == kind) && NewsSearch.matches(query, title: $0.title, source: $0.publisher) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !library.saved.isEmpty {
                MobileNewsPageHeading(title: "Your reading list", filterName: "Saved item kind", filter: kind?.rawValue.capitalized ?? "All saved") {
                    Picker("Saved item kind", selection: $kind) {
                        Text("All saved").tag(Optional<NewsBookmark.Kind>.none)
                        ForEach(NewsBookmark.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional.some($0)) }
                    }.pickerStyle(.inline).labelsHidden()
                }
            }
            if let problem = library.problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
            if let removed = undo.item {
                Button { undo.restore(in: library) } label: {
                    Label("Undo removal of \(removed.title)", systemImage: "arrow.uturn.backward").font(.subheadline).frame(minHeight: 44)
                }
            }
            if items.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No saved items" : "No matching saved items", systemImage: "bookmark", description: Text("Saved titles, sources and supplied excerpts stay available on this device."))
            } else {
                MobileNewsPanel(verticalPadding: 2) {
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider() }
                            savedRow(item)
                        }
                    }
                }
            }
            if !items.isEmpty {
                Text("Original articles require a connection.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func savedRow(_ item: NewsBookmark) -> some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
        return layout {
            NewsNavigationLink { NewsSavedDetail(item: item, library: library) } label: {
                HStack(alignment: .top, spacing: 10) {
                    if item.kind == .skill {
                        SkillIconBadge(size: 30)
                    } else { NewsSourceMark(name: item.publisher, size: 30) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.publisher + " · " + item.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                        Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(typeSize.isAccessibilitySize ? nil : 3).fixedSize(horizontal: false, vertical: true)
                        Text("Saved \(item.savedAt.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 44).multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(role: .destructive) { undo.remove(id: item.id, aliases: item.aliases, from: library) } label: {
                Image(systemName: "bookmark.slash").font(.system(size: 16))
                    .frame(width: 44, height: 44, alignment: typeSize >= .xxLarge ? .leading : .trailing)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(item.title) from saved")
        }
        .padding(.vertical, 10)
        .contextMenu {
            if let url = item.url {
                Link("Open original", destination: url)
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Button("Remove from saved", role: .destructive) {
                undo.remove(id: item.id, aliases: item.aliases, from: library)
            }
        }
    }
}
#endif
