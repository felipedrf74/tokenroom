import SwiftUI

#if os(macOS)
struct MacNewsFollowing: View {
    private enum SourceGroup: String, CaseIterable { case all = "All", tools = "Tools & Labs", voices = "Voices", status = "Status" }
    @State private var group: SourceGroup = .all
    @Bindable var news: NewsStore
    @Bindable var library: NewsLibrary
    var query = ""
    var suggestedProviders: Set<String> = []
    private var tools: [FeedSource] { FeedSource.toggles.filter { NewsSearch.matches(query, title: $0.name, source: "") } }
    private var voices: [NewsVoice] { NewsVoice.catalog.filter { $0.role == .voice && NewsSearch.matches(query, title: $0.name, source: "") } }
    private var discussion: [NewsVoice] { NewsVoice.catalog.filter { $0.role == .discussion && NewsSearch.matches(query, title: $0.name, source: "") } }
    private var statuses: [FeedSource] { NewsStatusSource.catalog.filter { NewsSearch.matches(query, title: $0.name, source: "") } }
    private var hasMatches: Bool {
        switch group {
        case .all: return !tools.isEmpty || !voices.isEmpty || !discussion.isEmpty || !statuses.isEmpty || matchingLabs
        case .tools: return !tools.isEmpty || matchingLabs
        case .voices: return !voices.isEmpty || !discussion.isEmpty
        case .status: return !statuses.isEmpty
        }
    }
    private var matchingLabs: Bool { news.vendorChoices.contains { NewsSearch.matches(query, title: $0.name, source: "") } }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MacNewsHeader(title: "Following", subtitle: "Choose the sources for your briefing. Follows stay on this device.")
            HStack {
                MacNewsPillBar(selection: $group, options: SourceGroup.allCases.map { ($0, $0.rawValue) })
                Spacer()
                if !suggestedProviders.isEmpty, group == .all || group == .tools {
                    Button("Add the tools I use") {
                        news.followedSources.formUnion(FeedSource.toggles.filter { $0.provider.map { suggestedProviders.contains($0.rawValue) } ?? false }.map(\.id))
                    }.help("Adds matching official feeds to your current choices")
                }
            }
            if query.isEmpty, !news.newSources.isEmpty {
                sourceSection("New sources", note: "Added in this update. None is followed until you turn it on.", dismiss: { news.dismissNewSources() }) {
                    ForEach(news.newSources) { sourceRow($0) }
                }
            }
            if group == .all || group == .tools {
                if !tools.isEmpty {
                    sourceSection("Tools") { ForEach(tools) { sourceRow($0) } }
                }
                let labs = news.vendorChoices.filter { NewsSearch.matches(query, title: $0.name, source: "") }
                if !labs.isEmpty {
                    sourceSection("Model labs") {
                        ForEach(labs, id: \.id) { lab in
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
            if group == .all || group == .voices, !voices.isEmpty {
                sourceSection("Curated voices", note: "Public articles, with links to each X profile or website. Following here doesn't follow an account on X.") {
                    ForEach(voices) { voiceRow($0) }
                }
            }
            if group == .all || group == .voices, !discussion.isEmpty {
                sourceSection("Discussion & industry", note: "What the industry is reading and releasing. Public feeds, checked every few hours.") {
                    ForEach(discussion) { voiceRow($0) }
                }
            }
            if group == .all || group == .status, !statuses.isEmpty {
                sourceSection("Provider status", note: "Opt-in provider reports. Personal resets stay in Usage.") { ForEach(statuses) { sourceRow($0) } }
            }
            if !query.isEmpty, !hasMatches {
                ContentUnavailableView.search(text: query)
            }
        }
    }
    private func voiceRow(_ voice: NewsVoice) -> some View {
        hairlineRow {
            HStack(alignment: .center, spacing: 12) {
                NewsNavigationLink { NewsVoiceDetail(voice: voice, news: news, library: library) } label: {
                    HStack(spacing: 12) {
                        MonogramMark(text: initials(voice.name), tint: TokenroomTokens.newsMonogramTint, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(voice.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                            Text(voice.feed == nil ? "X profile only" : "Articles · Public feed").font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText)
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
            if let note { Text(note).font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText) }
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
                        MacNewsSourceMark(sourceID: source.id, name: source.name, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                            if let caption = health?.followingCaption {
                                Text(caption).font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText)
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
    private func initials(_ name: String) -> String { name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined() }
}

struct MacNewsSkillsShelf: View {
    @Bindable var skills: SkillsStore
    @Bindable var library: NewsLibrary
    var query = ""
    private var matching: [SkillListing] { skills.listings.filter { NewsSearch.matches(query, title: $0.name + " " + ($0.summary ?? ""), source: $0.owner) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MacNewsHeader(title: "Skills", subtitle: "Discover skills in the ClawHub ecosystem")
            VStack(alignment: .leading, spacing: 8) {
                MacNewsPillBar(
                    selection: Binding<SkillSort>(get: { skills.sort }, set: { sort in Task { await skills.refresh(sort: sort) } }),
                    options: SkillSort.allCases.map { ($0, $0.label) }
                )
                HStack(spacing: 6) {
                    if let date = skills.checkedAt {
                        Text("ClawHub · Checked \(RelativeTime.ago(date))")
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                        Text("·")
                    }
                    Text(skills.sort.explanation)
                }
                .font(.caption)
                .foregroundStyle(TokenroomTokens.newsSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
                Text(SkillFeed.communityNote)
                    .font(.caption)
                    .foregroundStyle(TokenroomTokens.newsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if skills.isRefreshing { ProgressView("Checking skills…").controlSize(.small) }
            if let problem = skills.problem {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline)
                        if let retry = skills.retryAt { Text("Retry after \(retry.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText) }
                    }
                    Spacer()
                    Button("Retry skills") { Task { await skills.refresh(sort: skills.sort, force: true) } }
                }
            }
            if matching.isEmpty, !skills.isRefreshing {
                let empty = query.isEmpty && skills.checkedAt != nil && skills.problem == nil
                ContentUnavailableView(query.isEmpty ? (empty ? "No skills in this ranking" : "No skills loaded") : "No matching skills", systemImage: "sparkles", description: Text(query.isEmpty ? (empty ? "Choose another ranking or check again later." : "Try again when ClawHub is available.") : "Search filters this loaded shelf of up to 30 skills."))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 32, alignment: .top)], alignment: .leading, spacing: 0) {
                ForEach(matching) { item in
                    VStack(alignment: .leading, spacing: 0) {
                        Divider()
                        HStack(alignment: .top, spacing: 12) {
                            NewsNavigationLink { SkillListingDetail(item: item, sort: skills.sort, checkedAt: skills.checkedAt, library: library) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.rankText + " · " + item.owner).font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText)
                                    Text(item.name).font(.system(size: 18, weight: .semibold, design: .serif)).foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let summary = item.summary { Text(summary).font(.subheadline).foregroundStyle(TokenroomTokens.newsSecondaryText).lineLimit(3) }
                                    HStack(spacing: 12) {
                                        if let downloads = item.downloads { Label("\(downloads.formatted()) lifetime downloads", systemImage: "arrow.down.circle") }
                                        if let installs = item.installs { Label("\(installs.formatted()) lifetime installs", systemImage: "arrow.down.circle") }
                                        if let stars = item.stars {
                                            Label(stars.formatted(), systemImage: "star")
                                                .accessibilityLabel("\(stars.formatted()) stars")
                                        }
                                    }.font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText).padding(.top, 3)
                                }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            NewsSaveButton(library: library, item: item.bookmark(sort: skills.sort, checkedAt: skills.checkedAt), compact: true).buttonStyle(.borderless)
                        }.padding(.vertical, 12).macNewsRevealsActions()
                    }
                }
            }
            Link(destination: URL(string: "https://skills.sh")!) { NewsLinkLabel(title: "Explore skills.sh", symbol: "arrow.up.right") }
        }.task { await skills.refresh(sort: skills.sort) }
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
            MacNewsHeader(title: "Saved", subtitle: "Stories, models and skills kept on this device")
            MacNewsPillBar(
                selection: $kind,
                options: [(nil, "All")] + NewsBookmark.Kind.allCases.map { (Optional.some($0), $0.rawValue.capitalized) }
            )
            if let problem = library.problem { Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(TokenroomTokens.newsSecondaryText) }
            if let removed = undo.item {
                HStack {
                    Text("Removed \(removed.title)").font(.subheadline).lineLimit(2)
                    Spacer()
                    Button("Undo") { undo.restore(in: library) }.accessibilityLabel("Undo removal of \(removed.title)")
                }.padding(12).background(TokenroomTokens.cardFill, in: RoundedRectangle(cornerRadius: 8))
            }
            if items.isEmpty {
                ContentUnavailableView(library.saved.isEmpty ? "No saved items" : "No matching saved items", systemImage: "bookmark", description: Text(library.saved.isEmpty ? "Save stories and skills to find their details here, even when their feed changes." : "Change your search or item filter."))
            } else {
                MacNewsPanel(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        HStack(alignment: .top, spacing: 12) {
                            NewsNavigationLink { NewsSavedDetail(item: item, library: library) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    MacNewsSourceMark(name: item.publisher, size: 32)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(item.publisher + " · " + item.kind.rawValue.capitalized).font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText)
                                        Text(item.title).font(.system(size: 16, weight: .semibold, design: .serif)).foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text("Saved \(item.savedAt.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(TokenroomTokens.newsSecondaryText)
                                    }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            MacNewsRowAction {
                                Button(role: .destructive) { undo.remove(id: item.id, aliases: item.aliases, from: library) } label: {
                                    Image(systemName: "bookmark.slash").frame(width: 22, height: 24)
                                }.buttonStyle(.borderless).foregroundStyle(TokenroomTokens.newsSecondaryText)
                                    .help("Remove from saved").accessibilityLabel("Remove \(item.title)")
                            }
                        }.padding(.vertical, 10).macNewsRevealsActions()
                    }
                }
            }
        }
    }
}

private struct MacNewsPillBar<Option: Hashable>: View {
    @Binding var selection: Option
    var options: [(Option, String)]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = selection == option.0
                Button {
                    selection = option.0
                } label: {
                    Text(option.1)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(TokenroomTokens.newsSecondaryText))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                                    .overlay(Capsule().strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5))
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 1.5, y: 0.5)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}
#endif
