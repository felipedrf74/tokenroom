import SwiftUI

#if os(iOS) || os(macOS)
enum SkillFormatting {
    static func compactCount(_ count: Int, locale: Locale = .current) -> String {
        if count < 1_000 { return count.formatted(.number.locale(locale)) }
        return count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(locale))
    }

    static func metricsSummary(for item: SkillListing, similarCount: Int = 0, locale: Locale = .current) -> String? {
        var parts: [String] = []
        if let installs = item.installs { parts.append("\(compactCount(installs, locale: locale)) installs") }
        if let downloads = item.downloads { parts.append("\(compactCount(downloads, locale: locale)) downloads") }
        if let stars = item.stars { parts.append("★ \(compactCount(stars, locale: locale))") }
        if similarCount > 0 { parts.append("+\(similarCount) similar") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func metricsAccessibilityLabel(for item: SkillListing, similarCount: Int = 0, locale: Locale = .current) -> String {
        var parts: [String] = []
        if let installs = item.installs { parts.append("\(installs.formatted(.number.locale(locale))) lifetime installs") }
        if let downloads = item.downloads { parts.append("\(downloads.formatted(.number.locale(locale))) lifetime downloads") }
        if let stars = item.stars { parts.append("\(stars.formatted(.number.locale(locale))) stars") }
        if similarCount > 0 { parts.append("\(similarCount) similar \(similarCount == 1 ? "skill" : "skills")") }
        return parts.joined(separator: ", ")
    }

    @MainActor static func validCategory(_ selected: SkillCategory?, in skills: SkillsStore) -> SkillCategory? {
        guard skills.shelf == .curated, let selected, skills.curated.categories.contains(selected) else { return nil }
        return selected
    }

    @MainActor static func filteredRows(in skills: SkillsStore, category: SkillCategory?, query: String) -> [CuratedSkill] {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let base = skills.shelf == .curated ? skills.curated.shown(in: validCategory(category, in: skills), searching: searching) : skills.rows
        return base.filter {
            NewsSearch.matches(query, title: $0.listing.name + " " + ($0.listing.summary ?? ""), source: $0.listing.owner)
        }
    }
}

struct SkillIconBadge: View {
    var size: CGFloat = 32
    var body: some View {
        RoundedRectangle(cornerRadius: max(8, size * 0.28), style: .continuous)
            .fill(Color.primary.opacity(0.06))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: size * 0.44, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
    }
}

struct SkillCategoryFilterBar: View {
    var categories: [SkillCategory]
    @Binding var selected: SkillCategory?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(label: "All", isSelected: selected == nil) {
                    update(nil)
                }
                ForEach(categories) { category in
                    chip(label: category.label, isSelected: selected == category) {
                        update(selected == category ? nil : category)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityLabel("Skill categories")
    }

    private func update(_ next: SkillCategory?) {
        if reduceMotion {
            selected = next
        } else {
            withAnimation(.easeOut(duration: 0.14)) {
                selected = next
            }
        }
    }

    private func chip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? invertedForeground : AnyShapeStyle(.primary))
                .padding(.horizontal, 12)
                .padding(.vertical, chipVerticalPadding)
                .background(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.primary.opacity(0.06)), in: Capsule())
                .overlay {
                    if !isSelected {
                        Capsule().strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5)
                    }
                }
                .frame(minHeight: NewsControlMetrics.minimumHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var chipVerticalPadding: CGFloat {
        #if os(macOS)
        5
        #else
        7
        #endif
    }

    private var invertedForeground: AnyShapeStyle {
        #if os(macOS)
        AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
        #else
        AnyShapeStyle(Color(uiColor: .systemBackground))
        #endif
    }
}

struct SkillListingDetail: View {
    var item: SkillListing
    var shelf: SkillShelf
    var pick: CuratedSkill?
    var checkedAt: Date?
    @Bindable var library: NewsLibrary

    init(item: SkillListing, shelf: SkillShelf, pick: CuratedSkill? = nil, checkedAt: Date?, library: NewsLibrary) {
        self.item = item; self.shelf = shelf; self.pick = pick; self.checkedAt = checkedAt; self.library = library
    }

    init(item: SkillListing, sort: SkillSort, checkedAt: Date?, library: NewsLibrary) {
        self.init(item: item, shelf: .ranking(sort), checkedAt: checkedAt, library: library)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    SkillIconBadge(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.owner).font(.subheadline.weight(.semibold))
                        Text(["ClawHub", pick.flatMap { $0.category == .other ? nil : $0.category.label }].compactMap(\.self).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(NewsControlMetrics.secondaryText)
                    }
                }
                Text(item.name)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let why = pick?.why, !why.isEmpty {
                    Text(why)
                        .font(.caption)
                        .foregroundStyle(NewsControlMetrics.secondaryText)
                }
                if let summary = item.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.body)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: 580, alignment: .leading)
                }
                NewsDetailActions(library: library, item: item.bookmark(shelf: shelf, checkedAt: checkedAt), openLabel: "Open on ClawHub", showsHost: false)
                NewsDetailCard {
                    NewsDetailRow(label: "List", value: item.position(on: shelf))
                    if let pick, pick.category != .other {
                        Divider()
                        NewsDetailRow(label: "Category", value: pick.category.label)
                    }
                    if let installs = item.installs {
                        Divider()
                        NewsDetailRow(label: "Lifetime installs", value: installs.formatted(), monospaced: true)
                    }
                    if let downloads = item.downloads {
                        Divider()
                        NewsDetailRow(label: "Lifetime downloads", value: downloads.formatted(), monospaced: true)
                    }
                    if let stars = item.stars {
                        Divider()
                        NewsDetailRow(label: "Stars", value: stars.formatted(), monospaced: true)
                    }
                    Divider()
                    NewsDetailRow(label: "Version", value: item.version ?? "Not specified", monospaced: item.version != nil)
                    if let date = item.updatedAt {
                        Divider()
                        NewsDetailRow(label: "Updated", value: date.formatted(date: .abbreviated, time: .omitted))
                    }
                    Divider()
                    NewsDetailRow(label: "Agent compatibility", value: "Not specified")
                    if let checkedAt {
                        Divider()
                        NewsDetailRow(label: "List checked", value: checkedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Declared requirements")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    NewsDetailCard {
                        if item.requirements.isEmpty {
                            Text("Not specified")
                                .font(.subheadline)
                                .foregroundStyle(NewsControlMetrics.secondaryText)
                        } else {
                            ForEach(Array(item.requirements.enumerated()), id: \.offset) { index, requirement in
                                if index > 0 { Divider() }
                                Text(requirement)
                                    .font(.subheadline)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                if let similar = pick?.similar, !similar.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Similar skills (\(similar.count))")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        NewsDetailCard {
                            ForEach(Array(similar.enumerated()), id: \.element.id) { index, alt in
                                if index > 0 { Divider() }
                                NewsNavigationLink {
                                    SkillListingDetail(item: alt, shelf: shelf, pick: nil, checkedAt: checkedAt, library: library)
                                } label: {
                                    HStack(alignment: .center, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(alt.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text([alt.owner, SkillFormatting.metricsSummary(for: alt)].compactMap(\.self).joined(separator: " · "))
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(NewsControlMetrics.secondaryText)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .multilineTextAlignment(.leading)
                                        Image(systemName: "chevron.right")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .accessibilityHidden(true)
                                    }
                                    .frame(minHeight: NewsControlMetrics.minimumHeight)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 6) {
                    Text(SkillFeed.communityNote)
                    Text(shelf.explanation)
                    Text("Publisher metadata. Popularity does not establish compatibility. Tokenroom opens the listing for you to review.")
                }
                .font(.caption)
                .foregroundStyle(NewsControlMetrics.secondaryText)
            }.newsDetailLayout()
        }.newsReaderCanvas().navigationTitle("Skill")
    }
}
#endif
