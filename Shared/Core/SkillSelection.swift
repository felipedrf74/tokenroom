import Foundation

enum SkillReason: Equatable, Sendable {
    case connected(Provider)
    case widelyUsed
    case inUse
    case field(SkillCategory)
    case missed(SkillSelection.Gate)

    var text: String {
        switch self {
        case .connected(let provider): "Related to \(provider.displayName), which you use"
        case .widelyUsed: "Widely used"
        case .inUse: "In use"
        case .field(let category): category.label
        case .missed(.recent): "Not updated in over 18 months"
        case .missed(.used): "Little use so far"
        case .missed(.described): "Barely described"
        }
    }
}

struct CuratedSkill: Equatable, Sendable, Identifiable {
    var listing: SkillListing
    var category: SkillCategory
    var reasons: [SkillReason]
    var similar: [SkillListing] = []
    var id: String { listing.id }
    var why: String { reasons.prefix(2).map(\.text).joined(separator: " · ") }

    func pick(on shelf: SkillShelf) -> CuratedSkill? {
        shelf == .curated ? self : nil
    }
}

struct SkillSelection: Equatable, Sendable {
    enum Gate: String, CaseIterable, Sendable { case recent, used, described }

    static let sources: [SkillSort] = [.downloads, .development]
    static let limit = 24
    static let minimum = 10

    var skills: [CuratedSkill] = []
    var relaxed: [Gate] = []

    var categories: [SkillCategory] {
        SkillCategory.allCases.filter { category in skills.contains { $0.category == category } }
    }

    func shown(in category: SkillCategory? = nil, searching: Bool = false) -> [CuratedSkill] {
        if let category { return skills.filter { $0.category == category } }
        return searching ? skills : Array(skills.prefix(Self.limit))
    }

    static func curate(_ lists: [SkillSort: [SkillListing]], connected: Set<Provider>, now: Date) -> SkillSelection {
        let pool = merge(sources.map { lists[$0] ?? [] }).map { Entry($0, connected: connected) }.filter(\.isAllowed).sorted(by: Entry.precedes)
        var selection = SkillSelection()
        for dropped in 0...Gate.allCases.count {
            let gates = Gate.allCases.dropFirst(dropped)
            selection.relaxed = Array(Gate.allCases.prefix(dropped))
            let kept = pool.filter { entry in gates.allSatisfy { entry.passes($0, now: now) } }
            selection.skills = vary(fold(kept.filter { $0.isGood(now: now) } + kept.filter { !$0.isGood(now: now) }), now: now)
            if selection.skills.count >= minimum { break }
        }
        return selection
    }

    static func merge(_ lists: [[SkillListing]]) -> [SkillListing] {
        var order: [String] = [], byID: [String: SkillListing] = [:]
        for listing in lists.joined() {
            guard var kept = byID[listing.id] else {
                order.append(listing.id)
                byID[listing.id] = listing
                continue
            }
            kept.summary = kept.summary ?? listing.summary
            kept.version = kept.version ?? listing.version
            kept.updatedAt = kept.updatedAt ?? listing.updatedAt
            kept.createdAt = kept.createdAt ?? listing.createdAt
            kept.downloads = kept.downloads ?? listing.downloads
            kept.stars = kept.stars ?? listing.stars
            kept.installs = kept.installs ?? listing.installs
            kept.versionCount = kept.versionCount ?? listing.versionCount
            kept.categories = kept.categories ?? listing.categories
            kept.topics = kept.topics ?? listing.topics
            kept.recentDownloads = kept.recentDownloads ?? listing.recentDownloads
            kept.recentInstalls = kept.recentInstalls ?? listing.recentInstalls
            kept.isOfficial = kept.isOfficial ?? listing.isOfficial
            kept.isInstallable = kept.isInstallable ?? listing.isInstallable
            if kept.requirements.isEmpty { kept.requirements = listing.requirements }
            byID[listing.id] = kept
        }
        return order.compactMap { byID[$0] }
    }

    private static func fold(_ ranked: [Entry]) -> [Entry] {
        var kept: [Entry] = []
        for entry in ranked {
            if let index = kept.firstIndex(where: { $0.resembles(entry) }) {
                kept[index].similar.append(entry.listing)
            } else {
                kept.append(entry)
            }
        }
        return kept
    }

    private static func vary(_ ranked: [Entry], now: Date) -> [CuratedSkill] {
        var waiting = ranked, shown: [CuratedSkill] = [], owners: [String: Int] = [:], categories: [SkillCategory: Int] = [:]
        while !waiting.isEmpty {
            func best(cap: Int, good: Bool) -> Int? {
                var best: Int?, most = -Double.infinity
                for (index, entry) in waiting.enumerated() where owners[entry.owner, default: 0] < cap && entry.isGood(now: now) == good {
                    let value = entry.score - 0.3 * Double(categories[entry.category, default: 0])
                    if value > most { best = index; most = value }
                }
                return best
            }
            let varied = shown.count < 10 ? best(cap: 2, good: true) : nil
            guard let best = varied ?? best(cap: 3, good: true) ?? best(cap: 3, good: false) else { break }
            let next = waiting.remove(at: best)
            owners[next.owner, default: 0] += 1
            categories[next.category, default: 0] += 1
            shown.append(CuratedSkill(listing: next.listing, category: next.category, reasons: next.reasons(now: now), similar: next.similar))
        }
        return shown
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func use(_ listing: SkillListing) -> Double {
        let installs = listing.installs.map(Double.init), stars = listing.stars.map(Double.init)
        guard let installs, let stars else {
            return 0.7 * (installs.map { level($0, full: 500) } ?? stars.map { level($0, full: 30) } ?? 0)
        }
        let proven = min(level(installs, full: 500), level(stars, full: 30))
        let beyond = min(level(installs, full: 20_000), level(stars, full: 5_000))
        return proven + 0.5 * beyond
    }

    private static func level(_ count: Double, full: Double) -> Double {
        min(1, log10(1 + count) / log10(1 + full))
    }
}

private struct Entry {
    private static let abandoned = ["deprecated", "depreciated", "no longer maintained", "unmaintained"]
    private static let speculation: Set<String> = ["airdrop", "memecoin", "presale", "onchain", "x402", "perps", "defi", "usdc"]
    private static let filler: Set<String> = [
        "skill", "skills", "agent", "agents", "agentic", "ai", "tool", "tools", "toolkit", "cli", "mcp", "api", "pro", "plus", "max", "lite", "free", "official", "advanced",
        "openclaw", "clawdbot", "moltbot", "clawhub", "claude", "codex", "essentials", "workflow", "workflows", "guide", "helper", "assistant",
        "the", "a", "an", "and", "for", "with", "of", "to", "in",
    ]

    let listing: SkillListing
    let owner: String
    let category: SkillCategory
    let score: Double
    let connection: Provider?
    let isAllowed: Bool
    var similar: [SkillListing] = []
    private let summary: Set<String>
    private let summaryLength: Int
    private let cores: Set<Set<String>>

    init(_ listing: SkillListing, connected: Set<Provider>) {
        self.listing = listing
        owner = listing.owner.lowercased()
        let text = (listing.name + " " + (listing.summary ?? "")).lowercased()
        let name = SkillSelection.words(listing.name), slug = SkillSelection.words(listing.slug)
        let summary = SkillSelection.words(listing.summary ?? "")
        self.summary = Set(summary)
        summaryLength = summary.count
        category = SkillCategory.of(listing, title: Set(name + slug), summary: self.summary)
        cores = Set([slug, name].map { Set($0.filter { !Self.filler.contains($0) }.map(Self.stem)) }.filter { !$0.isEmpty })
        isAllowed = listing.isInstallable != false && !Self.abandoned.contains(where: text.contains)
            && !text.contains("on-chain") && self.summary.union(name).isDisjoint(with: Self.speculation)
        let title = Set(name + slug), topics = Set((listing.topics ?? []).flatMap(SkillSelection.words))
        connection = Provider.allCases.first { connected.contains($0) && !title.isDisjoint(with: $0.skillTerms) }
        let suitsATool = connection != nil || connected.contains { !topics.isDisjoint(with: $0.skillTerms) }
        score = 2 * SkillSelection.use(listing) + 2 * category.readerFit + (suitsATool ? 0.3 : 0)
    }

    static func precedes(_ a: Entry, _ b: Entry) -> Bool {
        a.score == b.score ? a.listing.id < b.listing.id : a.score > b.score
    }

    func passes(_ gate: SkillSelection.Gate, now: Date) -> Bool {
        switch gate {
        case .recent: (listing.updatedAt ?? now) > now.addingTimeInterval(-540 * 86_400)
        case .used: (listing.installs ?? 20) >= 20 && (listing.stars ?? 5) >= 5 && (listing.installs ?? listing.stars) != nil
        case .described: summaryLength >= 4
        }
    }

    func isGood(now: Date) -> Bool { SkillSelection.Gate.allCases.allSatisfy { passes($0, now: now) } }

    func reasons(now: Date) -> [SkillReason] {
        let missed = SkillSelection.Gate.allCases.filter { !passes($0, now: now) }.map(SkillReason.missed)
        var reasons = missed + (connection.map { [.connected($0)] } ?? [])
        if (listing.installs ?? 0) >= 500, (listing.stars ?? 0) >= 30 { reasons.append(.widelyUsed) }
        else if (listing.installs ?? 0) >= 100, (listing.stars ?? 5) >= 5 { reasons.append(.inUse) }
        if category != .other { reasons.append(.field(category)) }
        return reasons
    }

    func resembles(_ other: Entry) -> Bool {
        if !cores.isDisjoint(with: other.cores) { return true }
        let shared = summary.intersection(other.summary).count
        return shared >= 8 && 2 * shared >= summary.count + other.summary.count - shared
    }

    private static func stem(_ word: String) -> String {
        guard word.count >= 5, let suffix = ["ing", "er", "or", "s"].first(where: word.hasSuffix) else { return word }
        return String(word.dropLast(suffix.count))
    }
}

private extension Provider {
    var skillTerms: Set<String> {
        switch self {
        case .claude, .anthropicOrg: ["claude", "anthropic"]
        case .openai, .openaiOrg: ["codex", "openai", "chatgpt"]
        case .cursor: ["cursor"]
        case .copilot: ["copilot"]
        case .antigravity: ["antigravity", "gemini"]
        case .grok, .grokBot, .xaiOrg: ["grok", "xai"]
        case .devin: ["devin", "windsurf"]
        case .zai: ["zai", "glm"]
        case .kimiCode, .moonshot: ["kimi", "moonshot"]
        case .minimax: ["minimax"]
        case .opencodeGo: ["opencode"]
        case .openrouter: ["openrouter"]
        case .deepseek: ["deepseek"]
        case .vercelGateway: ["vercel"]
        }
    }
}
