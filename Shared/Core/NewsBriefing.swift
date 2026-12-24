import Foundation

struct NewsBriefingLimits: Equatable, Sendable {
    var activeStatus, topStories, newModels, toolReleases, voices, industry, retiring, recentStatus: Int

    static let mac = NewsBriefingLimits(activeStatus: 2, topStories: 3, newModels: 4, toolReleases: 6, voices: 4, industry: 4, retiring: 3, recentStatus: 2)
    static let mobile = NewsBriefingLimits(activeStatus: 2, topStories: 4, newModels: 4, toolReleases: 5, voices: 3, industry: 3, retiring: 3, recentStatus: 2)
}

struct NewsBriefingStory: Equatable, Sendable, Identifiable {
    var id: String { ranked.id }
    var ranked: NewsRankedStory
    var cluster: NewsStoryCluster
    var reason: String
    var repeatsReason = false

    var rowReason: String { repeatsReason ? "" : reason }
    var item: FeedItem { ranked.item }
    var members: [FeedItem] { ranked.members }
    var displayTitle: String { ranked.displayTitle }
    var signals: NewsRankingSignals { ranked.signals }
}

enum NewsBriefingLead: Equatable, Sendable { case story(NewsBriefingStory), model(ModelRelease) }
enum NewsBriefingEntry: Equatable, Sendable { case story(NewsBriefingStory), model(ModelRelease) }

struct NewsBriefing: Equatable, Sendable {
    var activeStatus: [NewsBriefingStory]
    var activeStatusOverflow: Int
    var lead: NewsBriefingLead?
    var topStories: [NewsBriefingStory]
    var newModels: [ModelRelease]
    var toolReleases, voices, industry: [NewsBriefingStory]
    var retiring: [ModelRelease]
    var recentStatus: [NewsBriefingStory]
    var statusChangesAt: Date?

    mutating func takeStatus(from other: NewsBriefing) {
        activeStatus = other.activeStatus
        activeStatusOverflow = other.activeStatusOverflow
        recentStatus = other.recentStatus
        statusChangesAt = other.statusChangesAt
    }

    mutating func refreshStatusReasons(now: Date) {
        for index in activeStatus.indices { activeStatus[index].reason = Self.reason(for: activeStatus[index].ranked, now: now) }
        for index in recentStatus.indices { recentStatus[index].reason = Self.reason(for: recentStatus[index].ranked, now: now) }
    }

    var isEmpty: Bool {
        activeStatus.isEmpty && lead == nil && topStories.isEmpty && newModels.isEmpty
            && toolReleases.isEmpty && voices.isEmpty && industry.isEmpty && retiring.isEmpty && recentStatus.isEmpty
    }

    var orderedEntries: [NewsBriefingEntry] {
        var entries = activeStatus.map(NewsBriefingEntry.story)
        if let lead {
            switch lead {
            case .story(let story): entries.append(.story(story))
            case .model(let model): entries.append(.model(model))
            }
        }
        entries += topStories.map(NewsBriefingEntry.story) + newModels.map(NewsBriefingEntry.model)
            + toolReleases.map(NewsBriefingEntry.story) + voices.map(NewsBriefingEntry.story)
            + industry.map(NewsBriefingEntry.story) + retiring.map(NewsBriefingEntry.model)
            + recentStatus.map(NewsBriefingEntry.story)
        return entries
    }

    static let activeStatusWindow: TimeInterval = 24 * 3600
    static let recentStatusWindow: TimeInterval = 72 * 3600
    private static let majorOpenLabVendors: Set<String> = ["meta-llama", "qwen", "mistralai", "nvidia", "cohere"]

    static func build(
        models: [ModelRelease], retiring: [ModelRelease], announcements: [FeedItem],
        sources: [FeedSource], context: NewsRankingContext, limits: NewsBriefingLimits = .mac
    ) -> NewsBriefing {
        let clusters = NewsClustering.fold(announcements, sources: sources, names: context.names, now: context.now)
        let clusterByID = Dictionary(clusters.map { ($0.id, $0) }) { first, _ in first }
        let ranked = NewsRanking.rankClusters(clusters, sources: sources, context: context, withinTodayWindow: true)
        let connectedGroups = context.connectedGroups

        func wrap(_ s: NewsRankedStory) -> NewsBriefingStory {
            let c = clusterByID[s.id] ?? NewsStoryCluster(lead: s.item, members: s.members, shape: .single, distinctSourceFamilies: s.distinctSourceFamilies, displayTitle: s.displayTitle)
            return NewsBriefingStory(ranked: s, cluster: c, reason: reason(for: s, now: context.now))
        }

        var usedIDs = Set<String>()
        let activeCandidates = ranked.filter {
            $0.signals.editorialClass == .status && $0.signals.incidentState == .active
                && $0.activityDate > .distantPast && context.now.timeIntervalSince($0.activityDate) <= activeStatusWindow
        }
        let activeStatus = activeCandidates.prefix(limits.activeStatus).map(wrap)
        usedIDs.formUnion(activeStatus.map(\.id))

        let topEligible = ranked.filter {
            !usedIDs.contains($0.id) && $0.signals.editorialClass != .status
                && !$0.signals.isBarePatch && !$0.signals.isMetadataOnly && !$0.signals.isDemotedCategoryOrPR && $0.score > 0
        }
        let topPicked = NewsRanking.selectDiverse(topEligible, limit: 1 + limits.topStories, maxPerSourceFamily: 1, maxPerAffinityGroup: 2, maxPatchRuns: 0)
        let heroStory = NewsRanking.selectHero(from: topPicked)
        let leadStory = heroStory.map(wrap)
        let railStories = topPicked.filter { $0.id != heroStory?.id }.prefix(limits.topStories).map(wrap)
        if let leadStory { usedIDs.insert(leadStory.id) }
        usedIDs.formUnion(railStories.map(\.id))

        let toolPool = ranked.filter {
            !usedIDs.contains($0.id) && !$0.signals.isMetadataOnly && !$0.signals.isDemotedCategoryOrPR
                && ($0.signals.editorialClass == .toolChangelog || $0.signals.editorialClass == .commitLog || $0.signals.editorialClass == .labBlog)
        }
        var pickedTools = NewsRanking.selectDiverse(toolPool, limit: limits.toolReleases, maxPerSourceFamily: 1, maxPatchRuns: 1, minPatchRunScore: 10)
        if pickedTools.count < limits.toolReleases {
            let pickedIDs = Set(pickedTools.map(\.id))
            pickedTools += NewsRanking.selectDiverse(toolPool.filter { !pickedIDs.contains($0.id) && !$0.signals.isBarePatch },
                                                     limit: limits.toolReleases - pickedTools.count, maxPerSourceFamily: 2, maxPatchRuns: 0)
        }
        let toolReleases = pickedTools.map(wrap)
        usedIDs.formUnion(toolReleases.map(\.id))

        let covered = ([leadStory].compactMap { $0 } + railStories + toolReleases).reduce(into: Set<String>()) {
            $0.formUnion(coveredModels(in: $1.ranked, names: context.names))
        }

        let rankedModels = models.filter { NewsEditions.isRecentModel($0, now: context.now) }.sorted {
            let lt = vendorTier($0.vendor, connectedGroups: connectedGroups), rt = vendorTier($1.vendor, connectedGroups: connectedGroups)
            return lt != rt ? lt > rt : ($0.created != $1.created ? $0.created > $1.created : $0.id < $1.id)
        }
        let leadModel = leadStory == nil ? rankedModels.first : nil
        let lead = leadStory.map(NewsBriefingLead.story) ?? leadModel.map(NewsBriefingLead.model)
        let newModels = selectNewModels(from: rankedModels, covered: covered.union(leadModel.map { [NewsModelNames.name(of: $0)] } ?? []),
                                        connectedGroups: connectedGroups, limit: limits.newModels)
        let usedModelIDs = Set((newModels + [leadModel].compactMap { $0 }).map(\.id))

        let voicePool = ranked.filter { !usedIDs.contains($0.id) && $0.signals.editorialClass == .voice && $0.score > 0 }
        let voices = NewsRanking.selectDiverse(voicePool, limit: limits.voices, maxPerSourceFamily: Set(voicePool.map(\.sourceFamily)).count <= 2 ? 2 : 1).map(wrap)
        usedIDs.formUnion(voices.map(\.id))

        let industry = NewsRanking.selectDiverse(ranked.filter { !usedIDs.contains($0.id) && $0.signals.editorialClass == .discussion && $0.score > 0 },
                                                 limit: limits.industry, maxPerSourceFamily: 2).map(wrap)
        usedIDs.formUnion(industry.map(\.id))

        let retiringPicked = Array(retiring.filter {
            !usedModelIDs.contains($0.id) && $0.expires.map { $0 > context.now && $0.timeIntervalSince(context.now) <= NewsEditions.retiringHorizon } == true
        }.sorted {
            let lDay = Int((($0.expires ?? .distantFuture).timeIntervalSince1970 / 86_400).rounded(.down))
            let rDay = Int((($1.expires ?? .distantFuture).timeIntervalSince1970 / 86_400).rounded(.down))
            if lDay != rDay { return lDay < rDay }
            let lt = vendorTier($0.vendor, connectedGroups: connectedGroups), rt = vendorTier($1.vendor, connectedGroups: connectedGroups)
            return lt != rt ? lt > rt : $0.id < $1.id
        }.prefix(limits.retiring))

        let activeIDs = Set(activeCandidates.map(\.id))
        let recentStatus = NewsRanking.selectDiverse(ranked.filter {
            !activeIDs.contains($0.id) && $0.signals.editorialClass == .status
                && $0.activityDate > .distantPast && context.now.timeIntervalSince($0.activityDate) <= recentStatusWindow
        }, limit: limits.recentStatus, maxPerSourceFamily: 1).map(wrap)

        let statusChangesAt = (activeCandidates.map { $0.activityDate.addingTimeInterval(activeStatusWindow) }
            + recentStatus.map { $0.ranked.activityDate.addingTimeInterval(recentStatusWindow) }).min()

        return NewsBriefing(
            activeStatus: activeStatus, activeStatusOverflow: max(0, activeCandidates.count - activeStatus.count),
            lead: lead, topStories: markingRepeats(railStories, after: leadStory?.reason), newModels: newModels,
            toolReleases: markingRepeats(toolReleases), voices: markingRepeats(voices), industry: markingRepeats(industry), retiring: retiringPicked, recentStatus: recentStatus, statusChangesAt: statusChangesAt
        )
    }

    static func markingRepeats(_ stories: [NewsBriefingStory], after lead: String? = nil) -> [NewsBriefingStory] {
        var previous = lead
        return stories.map { story in
            var story = story
            story.repeatsReason = story.reason == previous
            previous = story.reason
            return story
        }
    }

    static func reason(for story: NewsRankedStory, now: Date) -> String {
        let s = story.signals
        if s.editorialClass == .status { return statusReason(for: story, now: now) }
        if s.distinctSourceFamilies >= 2 {
            return s.hasOfficialAndCommentary ? "Official \u{00B7} Covered by \(s.distinctSourceFamilies) sources" : "Covered by \(s.distinctSourceFamilies) followed sources"
        }
        let classLabel: String = switch s.editorialClass {
        case .labBlog, .toolChangelog, .commitLog: "Followed official source"
        case .voice: "Followed voice"
        case .discussion: "Followed publication"
        case .status: "Followed status"
        }
        let primary = s.patchCount >= 2 ? "\(s.patchCount) patches folded"
            : s.isConnectedSource ? "Connected tool" : classLabel
        let secondary: String? = (s.patchCount >= 2 && s.isConnectedSource) ? "Connected tool"
            : s.isDeprecation ? "Deprecation notice"
            : s.isSecurity ? "Security update"
            : s.isModelLaunch ? "Model launch"
            : nil
        return secondary.map { "\(primary) \u{00B7} \($0)" } ?? primary
    }

    private static func statusReason(for story: NewsRankedStory, now: Date) -> String {
        let s = story.signals, isDated = story.activityDate > .distantPast
        let source = s.isConnectedSource ? "Connected tool" : "Followed status"
        if s.incidentState == .active, now.timeIntervalSince(story.activityDate) <= activeStatusWindow { return "Active incident \u{00B7} \(source)" }
        let state: String? = switch s.incidentState {
        case .active: isDated ? "Last update \(RelativeTime.ago(story.activityDate, now: now))" : nil
        case .resolved: isDated ? "Resolved \(RelativeTime.ago(story.activityDate, now: now))" : "Resolved"
        case .maintenance: "Maintenance"
        case .unknown: nil
        }
        let primary = s.componentCount >= 2 ? "\(s.componentCount) components affected" : source
        return state.map { "\(primary) \u{00B7} \($0)" } ?? primary
    }

    private static func vendorTier(_ vendor: String, connectedGroups: Set<ProviderAffinityGroup>) -> Int {
        let lower = vendor.lowercased()
        if ProviderAffinityGroup.from(vendor: lower).map(connectedGroups.contains) == true { return 3 }
        if ModelFeed.defaultVendors.contains(lower) { return 2 }
        return majorOpenLabVendors.contains(lower) ? 1 : 0
    }

    private static func coveredModels(in story: NewsRankedStory, names: NewsModelNames) -> [String] {
        let named = names.mentions(in: story.item.displayTitle)
        return (named.isEmpty ? names.mentions(in: story.item.displayExcerpt ?? "", byteLimit: 160) : named).compactMap(\.name)
    }

    private static func selectNewModels(
        from ranked: [ModelRelease], covered: Set<String>, connectedGroups: Set<ProviderAffinityGroup>, limit: Int
    ) -> [ModelRelease] {
        guard limit > 0 else { return [] }
        let majorLabs = ranked.filter { vendorTier($0.vendor, connectedGroups: connectedGroups) >= 1 && ($0.promptPrice ?? 0) > 0 }
        var seen = covered, vendorDays = Set<String>(), first: [ModelRelease] = [], siblings: [ModelRelease] = []
        for model in majorLabs.isEmpty ? ranked : majorLabs where seen.insert(NewsModelNames.name(of: model)).inserted {
            let day = Int((model.created.timeIntervalSince1970 / 86_400).rounded(.down))
            if vendorDays.insert("\(model.vendor.lowercased())|\(day)").inserted { first.append(model) } else { siblings.append(model) }
        }
        return Array((first + siblings).prefix(limit))
    }
}
