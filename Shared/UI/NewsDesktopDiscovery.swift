import SwiftUI

#if os(macOS)
struct MacNewsFollowing: View {
    @State private var group: NewsFollowingGroup = .all
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var query = ""
    var suggestedProviders: Set<String> = []
    private var results: NewsFollowingResults { NewsFollowingResults(vendorChoices: news.vendorChoices, query: query) }
    var body: some View {
        let filtered = results
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    Picker("Source group", selection: $group) {
                        ForEach(NewsFollowingGroup.allCases, id: \.self) { Text($0.desktopLabel).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    if !suggestedProviders.isEmpty, group == .all || group == .tools {
                        Button("Add the tools I use") {
                            news.followedSources.formUnion(NewsFollowingResults.suggestedSourceIDs(for: suggestedProviders))
                        }.help("Adds matching official feeds to your current choices")
                    }
                }
                Text("Choose the sources for your briefing. Follows stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if query.isEmpty, !news.newSources.isEmpty {
                sourceSection("New sources", note: "Added in this update. None is followed until you turn it on.", dismiss: { news.dismissNewSources() }) {
                    ForEach(news.newSources) { sourceRow($0) }
                }
            }
            if group == .all || group == .tools {
                if !filtered.tools.isEmpty {
                    sourceSection("Tools") { ForEach(filtered.tools) { sourceRow($0) } }
                }
                if !filtered.labs.isEmpty {
                    sourceSection("Model labs") {
                        ForEach(filtered.labs) { lab in
                            hairlineRow {
                                Toggle(isOn: Binding(get: { news.followedVendors.contains(lab.id) }, set: { on in
                                    if on { news.followedVendors.insert(lab.id) } else { news.followedVendors.remove(lab.id) }
                                })) {
                                    HStack(spacing: 12) {
                                        LabMark(vendor: lab.id, name: lab.name, size: 28)
                                        Text(lab.name).font(.subheadline.weight(.medium))
                                    }
                                }.toggleStyle(NewsFollowToggleStyle()).accessibilityLabel("Follow \(lab.name) models")
                            }
                        }
                    }
                }
            }
            if group == .all || group == .voices, !filtered.voices.isEmpty {
                sourceSection("Curated voices", note: "Public articles, with links to each X profile or website. Following here doesn't follow an account on X.") {
                    ForEach(filtered.voices) { voiceRow($0) }
                }
            }
            if group == .all || group == .voices, !filtered.discussion.isEmpty {
                sourceSection("Discussion & industry", note: "What the industry is reading and releasing. Public feeds, checked every few hours.") {
                    ForEach(filtered.discussion) { voiceRow($0) }
                }
            }
            if group == .all || group == .status, !filtered.statuses.isEmpty {
                sourceSection("Provider status", note: "Opt-in provider reports. Personal resets stay in Usage.") { ForEach(filtered.statuses) { sourceRow($0) } }
            }
            if !query.isEmpty, !filtered.hasMatches(in: group) {
                ContentUnavailableView.search(text: query)
            }
        }
    }
    private func voiceRow(_ voice: NewsVoice) -> some View {
        hairlineRow {
            HStack(alignment: .center, spacing: 12) {
                NewsNavigationLink { NewsVoiceDetail(voice: voice, news: news, library: library) } label: {
                    HStack(spacing: 12) {
                        MonogramMark(text: NewsFollowingResults.initials(for: voice.name), tint: TokenroomTokens.newsMonogramTint, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(voice.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                            Text(voice.feed == nil ? "X profile only" : "Articles · Public feed").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.multilineTextAlignment(.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Toggle("Follow \(voice.name)", isOn: Binding(get: { news.followedVoices.contains(voice.id) }, set: { on in
                    if on { news.followedVoices.insert(voice.id) } else { news.followedVoices.remove(voice.id) }
                })).toggleStyle(NewsFollowToggleStyle(showsLabel: false)).accessibilityLabel("Follow \(voice.name)")
            }
            if let source = voice.feed, news.followedVoices.contains(voice.id) { NewsSourceHealth(news: news, source: source).padding(.leading, 40) }
        }
    }
    private func sourceSection<Rows: View>(_ title: String, note: String? = nil, dismiss: (() -> Void)? = nil, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let dismiss {
                    Spacer()
                    Button("Dismiss", action: dismiss).help("Hide these suggestions. Each source stays in its list below.")
                        .accessibilityLabel("Dismiss new sources")
                }
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 32, alignment: .top)], alignment: .leading, spacing: 0, content: rows)
                .padding(.top, 4)
        }
    }
    private func hairlineRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 6, content: content).padding(.vertical, 8)
        }
    }
    private func sourceRow(_ source: FeedSource) -> some View {
        let health = news.sources.contains(where: { $0.id == source.id }) ? news.sourceHealth(for: source) : nil
        return hairlineRow {
            HStack(spacing: 12) {
                NewsNavigationLink { NewsSourceDetail(news: news, library: library, source: source) } label: {
                    HStack(spacing: 12) {
                        NewsSourceMark(sourceID: source.id, name: source.name, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                            if let caption = health?.followingCaption {
                                Text(caption).font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.multilineTextAlignment(.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Toggle("Follow \(source.name)", isOn: Binding(get: { news.isFollowing(source) }, set: { on in news.setFollowing(source, on) }))
                    .toggleStyle(NewsFollowToggleStyle(showsLabel: false)).accessibilityLabel("Follow \(source.name)")
            }
            if health != nil { NewsSourceHealth(news: news, source: source, showsCaption: false).padding(.leading, 40) }
        }
    }
}

struct MacNewsSkillsShelf: View {
    @Bindable var skills: SkillsStore
    @Bindable var library: NewsLibrary
    var query = ""
    var suggestedProviders: Set<String> = []
    @State private var selectedCategory: SkillCategory? = nil
    private var activeCategory: SkillCategory? { SkillFormatting.validCategory(selectedCategory, in: skills) }
    private var matching: [CuratedSkill] { SkillFormatting.filteredRows(in: skills, category: selectedCategory, query: query) }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Skill list", selection: Binding<SkillShelf>(get: { skills.shelf }, set: { shelf in Task { await skills.show(shelf) } })) {
                    ForEach(SkillShelf.all) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Text(SkillFeed.communityNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if skills.shelf == .curated, skills.curated.categories.count > 1 {
                    SkillCategoryFilterBar(categories: skills.curated.categories, selected: $selectedCategory)
                        .padding(.top, 4)
                }
            }
            if skills.isShelfRefreshing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking skills…").font(.caption).foregroundStyle(.secondary)
                }
            }
            if matching.isEmpty, !skills.isShelfRefreshing {
                emptyOrErrorState
            } else {
                if let problem = skills.shelfProblem {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.primary)
                            if let retry = skills.shelfRetryAt {
                                Text("Retry after \(retry.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Button("Retry") { Task { await skills.show(skills.shelf, force: true) } }
                            .controlSize(.small)
                            .disabled(skills.isShelfRefreshing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 32, alignment: .top)], alignment: .leading, spacing: 0) {
                    ForEach(matching) { row in
                        skillCard(row)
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
                    .disabled(skills.isShelfRefreshing)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else if let category = activeCategory {
            ContentUnavailableView {
                Label("No skills in \(category.label)", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Show all categories or choose another list.")
            } actions: {
                Button("Show all categories") { selectedCategory = nil }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            let empty = skills.shelfCheckedAt != nil
            ContentUnavailableView(empty ? "No skills in this list" : "No skills loaded", systemImage: "puzzlepiece.extension",
                                   description: Text(empty ? "Choose another list or check again later." : "Try again when ClawHub is available."))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
    }

    private func skillCard(_ row: CuratedSkill) -> some View {
        let item = row.listing
        let bookmark = item.bookmark(shelf: skills.shelf, checkedAt: skills.shelfCheckedAt)
        let saved = library.isSaved(id: bookmark.id, aliases: bookmark.aliases)
        return VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: 12) {
                NewsNavigationLink {
                    SkillListingDetail(item: item, shelf: skills.shelf, pick: row.pick(on: skills.shelf), checkedAt: skills.shelfCheckedAt, library: library)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if skills.shelf != .curated, let rank = item.sourceRank {
                                    Text("#\(rank)")
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(item.owner)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    if skills.shelf != .curated, let rank = item.sourceRank {
                                        Text("#\(rank)")
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(item.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text(item.owner)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let summary = item.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !row.why.isEmpty {
                            Text(row.why)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let metrics = SkillFormatting.metricsSummary(for: item, similarCount: row.similar.count) {
                            Text(metrics)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                                .accessibilityLabel(SkillFormatting.metricsAccessibilityLabel(for: item, similarCount: row.similar.count))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                NewsSaveButton(library: library, item: bookmark, compact: true).buttonStyle(.borderless)
            }
            .padding(.vertical, 12)
            .macNewsRevealsActions()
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
}

struct MacNewsSavedList: View {
    @Bindable var library: NewsLibrary
    var query = ""
    @State private var kind: NewsBookmark.Kind?
    @State private var undo = NewsRemovalUndo()
    private var items: [NewsBookmark] { library.saved.filter { (kind == nil || $0.kind == kind) && NewsSearch.matches(query, title: $0.title, source: $0.publisher) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !library.saved.isEmpty {
                HStack {
                    Picker("Saved item kind", selection: $kind) {
                        Text("All").tag(Optional<NewsBookmark.Kind>.none)
                        ForEach(NewsBookmark.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional.some($0)) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                }
            }
            if let problem = library.problem { Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.secondary) }
            if let removed = undo.item {
                HStack {
                    Text("Removed \(removed.title)").font(.subheadline).lineLimit(2)
                    Spacer()
                    Button("Undo") { undo.restore(in: library) }.accessibilityLabel("Undo removal of \(removed.title)")
                }.padding(12).background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if items.isEmpty {
                ContentUnavailableView(library.saved.isEmpty ? "No saved items" : "No matching saved items", systemImage: "bookmark", description: Text(library.saved.isEmpty ? "Save stories, models, and skills to keep their details here, even offline." : "Change your search or item filter."))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                MacNewsPanel(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        HStack(alignment: .top, spacing: 12) {
                            NewsNavigationLink { NewsSavedDetail(item: item, library: library) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    if item.kind == .skill {
                                        SkillIconBadge(size: 28)
                                    } else {
                                        NewsSourceMark(name: item.publisher, size: 28)
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(item.publisher + " · " + item.kind.rawValue.capitalized)
                                            Text("·").foregroundStyle(.tertiary)
                                            Text("Saved \(item.savedAt.formatted(date: .abbreviated, time: .omitted))")
                                        }.font(.caption).foregroundStyle(.secondary)
                                        Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            MacNewsRowAction {
                                Button(role: .destructive) { undo.remove(id: item.id, aliases: item.aliases, from: library) } label: {
                                    Image(systemName: "bookmark.slash").frame(width: 22, height: 24)
                                }.buttonStyle(.borderless).foregroundStyle(.secondary)
                                    .help("Remove from saved").accessibilityLabel("Remove \(item.title)")
                            }
                        }
                        .padding(.vertical, 10)
                        .macNewsRevealsActions()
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
            }
        }
    }
}
#endif
