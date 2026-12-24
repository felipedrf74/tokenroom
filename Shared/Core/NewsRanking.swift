import Foundation

enum NewsEditorialClass: String, Equatable, Hashable, Sendable {
    case labBlog, toolChangelog, commitLog, status, voice, discussion

    var baseWeight: Double {
        switch self {
        case .labBlog, .toolChangelog: 30
        case .voice: 28
        case .discussion, .status: 14
        case .commitLog: 12
        }
    }

    var todayWindow: TimeInterval {
        switch self {
        case .labBlog, .voice: 14 * 86_400
        case .toolChangelog, .commitLog: 10 * 86_400
        case .discussion: 5 * 86_400
        case .status: 3 * 86_400
        }
    }

    func halfLifeHours(incidentState: NewsIncidentState) -> Double {
        switch self {
        case .status: incidentState == .active ? 4 : 6
        case .commitLog: 18
        case .discussion: 24
        case .toolChangelog: 48
        case .labBlog: 60
        case .voice: 72
        }
    }
}

extension FeedSource {
    var sourceFamily: String { partOf ?? id }

    static let voiceEditorialClasses: [String: NewsEditorialClass] = Dictionary(
        uniqueKeysWithValues: NewsVoice.catalog.map { ($0.id, $0.role == .discussion ? .discussion : .voice) }
    )

    var editorialClass: NewsEditorialClass {
        switch kind {
        case .officialStatus: .status
        case .commentary: Self.voiceEditorialClasses[id] ?? (id.hasPrefix("discussion-") ? .discussion : .voice)
        case .officialAnnouncement:
            if isCommitLog { .commitLog }
            else if url.path.hasSuffix("/releases.atom") || id == "claude-code" || id == "codex-changelog" { .toolChangelog }
            else { .labBlog }
        }
    }
}

enum ProviderAffinityGroup: String, CaseIterable, Hashable, Sendable {
    case anthropic, openai, xai, moonshot, cursor, copilot, antigravity
    case devin, zai, minimax, opencodeGo, openrouter, deepseek, vercelGateway

    private static let vendorMap: [String: Self] = [
        "anthropic": .anthropic, "openai": .openai, "x-ai": .xai, "google": .antigravity,
        "z-ai": .zai, "moonshotai": .moonshot, "minimax": .minimax, "deepseek": .deepseek
    ]

    init(provider: Provider) {
        self = switch provider {
        case .claude, .anthropicOrg: .anthropic
        case .openai, .openaiOrg: .openai
        case .grok, .grokBot, .xaiOrg: .xai
        case .kimiCode, .moonshot: .moonshot
        case .cursor: .cursor
        case .copilot: .copilot
        case .antigravity: .antigravity
        case .devin: .devin
        case .zai: .zai
        case .minimax: .minimax
        case .opencodeGo: .opencodeGo
        case .openrouter: .openrouter
        case .deepseek: .deepseek
        case .vercelGateway: .vercelGateway
        }
    }

    static func from(vendor: String) -> Self? { vendorMap[vendor.lowercased()] }
}

enum NewsIncidentState: String, Equatable, Hashable, Sendable {
    case active, resolved, maintenance, unknown
}

enum NewsStatusParser {
    private static let prefix = #"(?i)^\s*(?:status\s*:\s*|(?:[a-z]{3}\s+\d{1,2}\s*,?\s*\d{1,2}:\d{2}\s+utc\s+))"#
    private static let tail = #"(?:\b|$|[\s\-–—:])"#
    private static let resolvedRegex = try! NSRegularExpression(pattern: prefix + #"(?:resolved|postmortem|completed|已解决|恢复正常)"# + tail)
    private static let activeRegex = try! NSRegularExpression(pattern: prefix + #"(?:investigating|identified|monitoring|in progress|verifying|degraded|partial outage|major outage|outage|性能下降|服务异常|故障)"# + tail)
    private static let maintenanceRegex = try! NSRegularExpression(pattern: prefix + #"(?:scheduled|maintenance|计划维护|维护中)"# + tail)

    static func state(of item: FeedItem) -> NewsIncidentState {
        guard item.kind == .officialStatus else { return .unknown }
        return state(fromExcerpt: item.displayExcerpt ?? item.observedUpdates?.first?.excerpt)
    }

    static func state(fromExcerpt raw: String?) -> NewsIncidentState {
        guard let raw else { return .unknown }
        let trimmed = (raw.contains("<") ? FeedParser.plainExcerptText(raw) : raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }
        let head = String(trimmed.prefix(120))
        let range = NSRange(head.startIndex..<head.endIndex, in: head)
        if resolvedRegex.firstMatch(in: head, range: range) != nil { return .resolved }
        if activeRegex.firstMatch(in: head, range: range) != nil { return .active }
        if maintenanceRegex.firstMatch(in: head, range: range) != nil { return .maintenance }
        return .unknown
    }
}

struct NewsRankingContext: Equatable, Sendable {
    var now: Date
    var connectedProviders: Set<Provider> = []
    var followedVendors: Set<String> = []
    var readIDs: Set<String> = []
    var visitBaseline: Date = .distantPast
    var names: NewsModelNames

    init(now: Date, connectedProviders: Set<Provider> = [], followedVendors: Set<String> = [], readIDs: Set<String> = [], visitBaseline: Date = .distantPast,
         knownModels: [ModelRelease] = [], names: NewsModelNames? = nil) {
        self.now = now
        self.connectedProviders = connectedProviders
        self.followedVendors = followedVendors
        self.readIDs = readIDs
        self.visitBaseline = visitBaseline
        self.names = names ?? NewsModelNames(knownModels)
    }

    init(now: Date, suggestedProviderIDs: Set<String>, followedVendors: Set<String> = [], readIDs: Set<String> = [], visitBaseline: Date = .distantPast,
         knownModels: [ModelRelease] = [], names: NewsModelNames? = nil) {
        self.init(now: now, connectedProviders: Set(suggestedProviderIDs.compactMap(Provider.init(rawValue:))),
                  followedVendors: followedVendors, readIDs: readIDs, visitBaseline: visitBaseline, knownModels: knownModels, names: names)
    }

    var connectedGroups: Set<ProviderAffinityGroup> { Set(connectedProviders.map(ProviderAffinityGroup.init(provider:))) }
}

struct NewsRankingSignals: Equatable, Sendable {
    var editorialClass: NewsEditorialClass
    var incidentState: NewsIncidentState
    var isConnectedSource, isModelLaunch, isDeprecation, isSecurity: Bool
    var isBarePatch, isMetadataOnly, isDemotedCategoryOrPR, isRead: Bool
    var distinctSourceFamilies: Int
    var hasOfficialAndCommentary: Bool
    var patchCount, componentCount: Int
}

struct NewsRankedStory: Equatable, Sendable, Identifiable {
    var id: String { item.stableID }
    var item: FeedItem
    var members: [FeedItem]
    var displayTitle: String
    var score: Double
    var signals: NewsRankingSignals
    var sourceFamily: String
    var affinityGroup: ProviderAffinityGroup?
    var distinctSourceFamilies: Int

    var activityDate: Date
    var sortDate: Date { item.sortDate }
    var isPatchRun: Bool { signals.patchCount >= 2 }
}

enum NewsRanking {
    static let futureGrace: TimeInterval = 300
    static let undatedFreshness = 0.15
    static let minimumFreshness = 0.05
    static let readMultiplier = 0.55
    static let unreadHeroFloor = 0.70

    private static let aiLexiconTokens: Set<String> = [
        "ai", "llm", "llms", "gpt", "claude", "anthropic", "openai", "gemini", "deepmind", "grok", "xai",
        "copilot", "cursor", "codex", "devin", "mistral", "deepseek", "qwen", "llama", "kimi", "minimax",
        "glm", "ollama", "openrouter", "model", "models", "agent", "agents", "agentic", "mcp", "inference",
        "token", "tokens", "prompt", "rlhf", "eval", "evals", "benchmark", "benchmarks", "neural",
        "transformer", "diffusion", "gpu", "tpu", "nvidia", "vllm", "rag", "embedding", "embeddings",
        "multimodal", "reasoning", "alignment"
    ]
    private static let huggingFaceBytes = Array("hugging face".utf8)
    private static let launchLeadWords: Set<String> = ["introducing", "announcing", "launching", "unveiling", "meet"]
    private static let launchPhraseBytes: [[UInt8]] = [
        "system card", "open weights", "open-weights", "generally available", "new model",
        "private preview", "public preview", "now available", "frontier model", "rolling out"
    ].map { Array($0.utf8) }
    private static let securityPrefixes = ["security", "vulnerabilit", "cve-20", "sandbox", "exploit"]
    private static let deprecationPrefixes = ["deprecat", "retir", "sunset"]
    private static let breakingBytes: [[UInt8]] = ["breaking change", "end of life", "shutting down"].map { Array($0.utf8) }
    private static let titleGlueWords: Set<String> = ["a", "an", "the", "our", "new", "and"]
    private static let availabilityBytes: [[UInt8]] = [
        "now available", "generally available", "is available", "is here", "rolling out", "public preview", "private preview", "open weights", "open-weights"
    ].map { Array($0.utf8) }
    private static let securityNoticeBytes: [[UInt8]] = [
        "security fix", "security update", "security patch", "security release", "security advisory", "security hardening"
    ].map { Array($0.utf8) }
    private static let fixPrefixes = ["fix", "patch", "resolv", "address", "mitigat"]
    private static let vulnerabilityToolWords: Set<String> = ["scanner", "scanners", "scanning", "scan", "scans", "report", "reports", "database"]
    private static let deprecationTitleWords: Set<String> = ["deprecated", "deprecates", "deprecating", "deprecation", "deprecations", "retiring", "retires", "sunsetting"]
    private static let deprecationNoticeBytes: [[UInt8]] = [
        "is deprecated", "are deprecated", "now deprecated", "been deprecated", "deprecated the ", "deprecates ", "deprecating ", "deprecation notice",
        "will be removed", "will be retired", "end of life"
    ].map { Array($0.utf8) }
    private static let safetyOverrideCategories: Set<String> = ["safety", "safety & security", "safety and alignment", "security", "retired"]
    private static let demotedCategories: Set<String> = [
        "company", "global affairs", "startup", "startups", "story", "stories", "science", "enterprise", "nonprofits"
    ]
    private static let caseStudyExcerptPrefixes: [[UInt8]] = ["discover how ", "see how ", "learn how ", "explore how "].map { Array($0.utf8) }
    private static let caseStudyTitleVerbs: Set<String> = ["puts", "uses", "turns", "lets", "leverages", "builds", "scales", "transforms"]
    private static let featureReleasePrefixBytes: [[UInt8]] = [
        "new features", "highlights", "added ", "what's changed added", "minor changes", "features:", "whats changed added"
    ].map { Array($0.utf8) }
    private static let metadataOnlyPhrases: [[UInt8]] = [
        "pypi:", "pip install", "npm install", "brew install", "built from public source", "sha-256:", "sha256:", "full changelog:"
    ].map { Array($0.utf8) }
    private static let substantiveReleaseMarkers: [[UInt8]] = [
        "new features", "highlights", "added ", "fixed ", "improved ", "changed ", "removed ", "breaking ", "minor changes", "bug fixes"
    ].map { Array($0.utf8) }
    private static let versionFillerWords: Set<String> = ["release", "version", "v", "cli", "desktop", "app", "update", "sdk", "python"]

    struct Semver: Equatable, Sendable { var major, minor, patch: Int; var prerelease: String? }

    static func tokenize(_ text: String, byteLimit: Int = .max, raw: Bool = false) -> [String] {
        var tokens: [String] = [], cur: [UInt8] = [], n = 0
        func flush() {
            var lo = 0, hi = cur.count
            while lo < hi && (cur[lo] == 45 || cur[lo] == 46) { lo += 1 }
            while hi > lo && (cur[hi - 1] == 45 || cur[hi - 1] == 46) { hi -= 1 }
            if hi > lo { tokens.append(String(decoding: cur[lo..<hi], as: UTF8.self)) }
            if raw, (hi > lo && cur.last == 46) || (hi <= lo && cur.contains(46)) { tokens.append(".") }
            else if raw, hi <= lo { tokens.append(",") }
            cur.removeAll(keepingCapacity: true)
        }
        for b in text.utf8 {
            if n >= byteLimit { break }
            n += 1
            let c = (b >= 65 && b <= 90) ? (b &+ 32) : b
            if (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 46 || c >= 128 {
                cur.append(c)
                if c == 0x91 || c == 0x90, cur.suffix(3).dropLast().elementsEqual([0xE2, 0x80]) { cur.replaceSubrange((cur.count - 3)..., with: [45]) }
            } else {
                if !cur.isEmpty { flush() }
                if raw, b > 32 { tokens.append(b == 58 ? ":" : b == 37 ? "%" : b == 43 ? "+" : ",") }
            }
        }
        if !cur.isEmpty { flush() }
        return tokens
    }

    private static func asciiLowercased(_ text: String, byteLimit: Int = .max) -> [UInt8] {
        text.utf8.prefix(byteLimit).map { ($0 >= 65 && $0 <= 90) ? ($0 &+ 32) : $0 }
    }

    private static func containsASCIIBytes(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        let n = needle.count, h = haystack.count
        guard n > 0, n <= h else { return false }
        let first = needle[0]
        for i in 0...(h - n) where haystack[i] == first {
            var j = 1
            while j < n && haystack[i + j] == needle[j] { j += 1 }
            if j == n { return true }
        }
        return false
    }

    private static func containsAny(_ bytes: [UInt8], _ phrases: [[UInt8]]) -> Bool {
        !bytes.isEmpty && phrases.contains { containsASCIIBytes(bytes, $0) }
    }

    private static func hasPrefixMatch(_ tokens: [String], _ prefixes: [String]) -> Bool {
        tokens.contains { t in prefixes.contains { t.hasPrefix($0) } }
    }

    static func isCustomerCaseStudy(titleTokens: [String], excerptBytes: [UInt8]) -> Bool {
        caseStudyExcerptPrefixes.contains { excerptBytes.starts(with: $0) }
            || (titleTokens.first == "how" && titleTokens.contains(where: caseStudyTitleVerbs.contains))
    }

    static func isMetadataOnlyRelease(excerpt: String) -> Bool {
        let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let bytes = asciiLowercased(trimmed, byteLimit: 400)
        return !containsAny(bytes, substantiveReleaseMarkers) && containsAny(bytes, metadataOnlyPhrases)
    }

    static func isFeatureRelease(excerpt: String) -> Bool {
        let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= 40 && containsAny(asciiLowercased(trimmed, byteLimit: 240), featureReleasePrefixBytes)
    }

    static func passesAITopicGate(_ item: FeedItem, source: FeedSource?) -> Bool {
        guard source?.requiresAITopic == true else { return true }
        let check: (String, Int) -> Bool = { text, limit in
            containsASCIIBytes(asciiLowercased(text, byteLimit: limit), huggingFaceBytes)
                || tokenize(text, byteLimit: limit).contains { aiLexiconTokens.contains($0) || $0.hasPrefix("gpt-") }
        }
        return check(item.displayTitle, .max) || item.displayExcerpt.map { check($0, 600) } == true
    }

    static func parseSemver(_ raw: String) -> Semver? {
        let pieces = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let nums = (pieces[0].split(separator: "+").first ?? pieces[0]).split(separator: ".").compactMap { Int($0) }
        guard nums.count >= 2 else { return nil }
        return Semver(major: nums[0], minor: nums[1], patch: nums.count >= 3 ? nums[2] : 0, prerelease: pieces.count > 1 ? String(pieces[1]) : nil)
    }

    static func fastReleaseVersion(of item: FeedItem) -> String? {
        let parts = item.duplicateKey.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace)
        if let last = parts.last {
            let cand = last.hasPrefix("v") ? String(last.dropFirst()) : String(last)
            if isVersionToken(cand) {
                let prefix = parts.dropLast().joined(separator: " ")
                let src = item.source.lowercased()
                if prefix.isEmpty || prefix == src || ["release", "version", "\(src) release", "\(src) version", "\(src) desktop", "\(src) cli"].contains(prefix) {
                    return cand
                }
            }
        }
        if let comps = item.link?.pathComponents, let idx = comps.firstIndex(of: "tag"), idx > 0, comps[idx - 1] == "releases", idx + 1 < comps.count {
            let segs = comps[idx + 1].lowercased().split(whereSeparator: { $0 == "-" || $0 == "@" })
            for i in segs.indices {
                let tail = segs[i...].joined(separator: "-")
                let cand = tail.hasPrefix("v") ? String(tail.dropFirst()) : tail
                if isVersionToken(cand) { return cand }
            }
        }
        return nil
    }

    private static func isVersionToken(_ text: String) -> Bool {
        let parts = (text.split(separator: "-", maxSplits: 1).first ?? Substring(text)).split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    static func nonVersionTitleWordCount(titleTokens: [String], source: String) -> Int {
        let sourceTokens = Set(tokenize(source))
        return titleTokens.reduce(into: 0) { count, token in
            guard !sourceTokens.contains(token), !versionFillerWords.contains(token) else { return }
            if !isVersionToken(token.hasPrefix("v") ? String(token.dropFirst()) : token) { count += 1 }
        }
    }

    static func isBareVersionTitle(_ item: FeedItem, titleTokens: [String]) -> Bool {
        guard item.title.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) || item.link != nil, fastReleaseVersion(of: item) != nil else { return false }
        return nonVersionTitleWordCount(titleTokens: titleTokens, source: item.source) < 3
    }

    static func hasSubstantivePatchSignal(title: String, excerpt: String, names: NewsModelNames = .init()) -> Bool {
        let tTok = tokenize(title), eTok = tokenize(excerpt, byteLimit: 600)
        if hasPrefixMatch(tTok, securityPrefixes) || hasPrefixMatch(eTok, securityPrefixes)
            || hasPrefixMatch(tTok, deprecationPrefixes) || hasPrefixMatch(eTok, deprecationPrefixes) { return true }
        let tBytes = asciiLowercased(title), eBytes = asciiLowercased(excerpt, byteLimit: 600)
        return containsAny(tBytes, breakingBytes) || containsAny(eBytes, breakingBytes)
            || containsAny(tBytes, launchPhraseBytes) || containsAny(eBytes, launchPhraseBytes)
            || !names.mentions(in: title).isEmpty || !names.mentions(in: excerpt, byteLimit: 600).isEmpty
    }

    private static func isLaunchTitle(_ tokens: [String], bytes: [UInt8], model: NewsModelNames.Mention?, source: FeedSource?) -> Bool {
        guard let model, let source else { return false }
        let isOwn = source.provider.map { ProviderAffinityGroup.from(vendor: model.vendor) == ProviderAffinityGroup(provider: $0) }
            ?? model.vendor.hasPrefix(source.id.prefix { $0 != "-" })
        let maker = NewsModelNames.vendorWords(for: model.vendor)
        guard isOwn, model.preceding.allSatisfy({ launchLeadWords.contains($0) || titleGlueWords.contains($0) || maker.contains($0) }) else { return false }
        return tokens.first.map(launchLeadWords.contains) == true || containsAny(bytes, availabilityBytes) || model.endsPhrase
    }

    private static func isSecurityNotice(_ tokens: [String], bytes: [UInt8]) -> Bool {
        if containsAny(bytes, securityNoticeBytes) || tokens.contains(where: { $0.hasPrefix("cve-20") }) { return true }
        return tokens.indices.contains { index in
            tokens[index].hasPrefix("vulnerabilit")
                && !(index + 1 < tokens.count && vulnerabilityToolWords.contains(tokens[index + 1]))
                && hasPrefixMatch(Array(tokens[max(0, index - 6)..<index]), fixPrefixes)
        }
    }

    static func freshnessFactor(for date: Date, editorialClass: NewsEditorialClass, incidentState: NewsIncidentState, now: Date) -> Double {
        if date > now.addingTimeInterval(futureGrace) { return 0 }
        if date == .distantPast { return undatedFreshness }
        return max(minimumFreshness, pow(2.0, -max(0, now.timeIntervalSince(date) / 3600) / editorialClass.halfLifeHours(incidentState: incidentState)))
    }

    static func editorialClass(for item: FeedItem, source: FeedSource?) -> NewsEditorialClass {
        if let source { return source.editorialClass }
        return switch item.kind ?? .officialAnnouncement {
        case .officialStatus: .status
        case .commentary: item.sourceID?.hasPrefix("discussion-") == true ? .discussion : .voice
        case .officialAnnouncement: .labBlog
        }
    }

    static func score(
        item: FeedItem, members: [FeedItem] = [], displayTitle: String? = nil, source: FeedSource?,
        distinctSourceFamilies: Int = 1, hasOfficialAndCommentary: Bool = false,
        patchCount: Int = 1, componentCount: Int = 1, context: NewsRankingContext
    ) -> NewsRankedStory {
        let edClass = editorialClass(for: item, source: source)
        let incidentState = NewsStatusParser.state(of: item)
        let leadTitle = item.displayTitle, excerpt = item.displayExcerpt ?? ""
        let family = source?.sourceFamily ?? item.sourceID ?? item.source
        let sourceGroup = source?.provider.map(ProviderAffinityGroup.init(provider:))
        let isConnected = sourceGroup.map(context.connectedGroups.contains) == true

        let tBytes = asciiLowercased(leadTitle), eBytes = excerpt.isEmpty ? [] : asciiLowercased(excerpt, byteLimit: 600)
        let tTokens = tokenize(leadTitle), eTokens = excerpt.isEmpty ? [] : tokenize(excerpt, byteLimit: 600)

        let cats = Set((item.categories ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let safetyOverride = !safetyOverrideCategories.isDisjoint(with: cats)
        let demotedCat = !demotedCategories.isDisjoint(with: cats) && !safetyOverride
        let researchOnly = cats.contains("research") && !safetyOverride && !cats.contains("product")
        let customerPR = edClass == .labBlog && isCustomerCaseStudy(titleTokens: tTokens, excerptBytes: eBytes)

        let semver: Semver? = (edClass == .toolChangelog || edClass == .commitLog || edClass == .labBlog)
            && (item.title.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) || item.link != nil)
            ? fastReleaseVersion(of: item).flatMap(parseSemver) : nil
        let isVersionTitle = patchCount >= 2 || (semver != nil && nonVersionTitleWordCount(titleTokens: tTokens, source: item.source) < 3)

        let titleModel = context.names.mentions(in: leadTitle).first
        func excerptNamesAModel() -> Bool { !context.names.mentions(in: excerpt, byteLimit: 600).isEmpty }
        let modelTitle = !isVersionTitle && !(demotedCat || customerPR) && (
            titleModel != nil || containsAny(tBytes, launchPhraseBytes)
                || (tTokens.first.map(launchLeadWords.contains) == true && (edClass == .labBlog || excerptNamesAModel()))
        )
        let modelExcerpt = !modelTitle && !(demotedCat || customerPR) && (containsAny(eBytes, launchPhraseBytes) || excerptNamesAModel())
        let isSecurity = hasPrefixMatch(tTokens, securityPrefixes) || hasPrefixMatch(eTokens, securityPrefixes)
        let isDeprecation = hasPrefixMatch(tTokens, deprecationPrefixes) || hasPrefixMatch(eTokens, deprecationPrefixes)
            || containsAny(tBytes, breakingBytes) || containsAny(eBytes, breakingBytes)

        let isMetadata = edClass == .toolChangelog && isVersionTitle && isMetadataOnlyRelease(excerpt: excerpt)
        let isFeature = edClass == .toolChangelog && isVersionTitle && !isMetadata && isFeatureRelease(excerpt: excerpt)

        let topicBonus = min(30.0, (modelTitle ? 18 : modelExcerpt ? 10 : 0) + (isFeature ? 10 : 0))
        let incidentBonus: Double = edClass != .status ? 0
            : incidentState == .active ? (isConnected ? 50 : 28)
            : (incidentState == .maintenance && isConnected && item.sortDate > .distantPast && abs(context.now.timeIntervalSince(item.sortDate)) <= 86_400 ? 8 : 0)

        let activityDate = item.activityDate(asOf: context.now)
        let freshness = freshnessFactor(for: activityDate, editorialClass: edClass, incidentState: incidentState, now: context.now)
        let isRead = !context.readIDs.isDisjoint(with: item.aliasIDs.union([item.stableID]))
        let base = (edClass.baseWeight + (isConnected ? 6 : 0) + topicBonus + incidentBonus) * freshness * (isRead ? readMultiplier : 1)

        let isBarePatch = patchCount >= 2 || (semver.map { $0.patch > 0 && $0.prerelease == nil } == true && isVersionTitle && !isFeature && !(modelExcerpt || isSecurity || isDeprecation))
        let demotedResearch = researchOnly && !(modelTitle || isSecurity || isDeprecation)
        var penalties = isMetadata ? 28.0 : (isBarePatch ? (patchCount >= 2 ? 14.0 : 18.0) : 0.0)
        if demotedCat { penalties += 18 } else if demotedResearch { penalties += 10 }
        if customerPR { penalties += 18 }
        if edClass == .status && incidentState == .resolved { penalties += 16 }

        let isTool = edClass == .toolChangelog, isOfficial = isTool || edClass == .labBlog
        let showsLaunch = isOfficial && !isVersionTitle && !demotedCat && !customerPR && isLaunchTitle(tTokens, bytes: tBytes, model: titleModel, source: source)
        let showsSecurity = isOfficial && (isSecurityNotice(tTokens, bytes: tBytes) || (isTool && isSecurityNotice(eTokens, bytes: eBytes)))
        let showsDeprecation = isOfficial && (!deprecationTitleWords.isDisjoint(with: tTokens) || containsAny(tBytes, deprecationNoticeBytes)
            || (isTool && containsAny(eBytes, deprecationNoticeBytes)))

        let signals = NewsRankingSignals(
            editorialClass: edClass, incidentState: incidentState, isConnectedSource: isConnected,
            isModelLaunch: showsLaunch, isDeprecation: showsDeprecation, isSecurity: showsSecurity,
            isBarePatch: isBarePatch, isMetadataOnly: isMetadata, isDemotedCategoryOrPR: demotedCat || customerPR || demotedResearch,
            isRead: isRead, distinctSourceFamilies: distinctSourceFamilies,
            hasOfficialAndCommentary: hasOfficialAndCommentary, patchCount: patchCount, componentCount: componentCount
        )
        return NewsRankedStory(
            item: item, members: members.isEmpty ? [item] : members, displayTitle: displayTitle ?? leadTitle,
            score: freshness == 0 ? 0 : base - penalties, signals: signals,
            sourceFamily: family, affinityGroup: sourceGroup, distinctSourceFamilies: distinctSourceFamilies, activityDate: activityDate
        )
    }

    static func rank(_ items: [FeedItem], sources: [FeedSource], context: NewsRankingContext, withinTodayWindow: Bool = false) -> [NewsRankedStory] {
        rankClusters(items.map { NewsStoryCluster(lead: $0, members: [$0], shape: .single, distinctSourceFamilies: 1, displayTitle: $0.displayTitle) },
                     sources: sources, context: context, withinTodayWindow: withinTodayWindow)
    }

    static func rankClusters(_ clusters: [NewsStoryCluster], sources: [FeedSource], context: NewsRankingContext, withinTodayWindow: Bool = false) -> [NewsRankedStory] {
        let byID = Dictionary(sources.map { ($0.id, $0) }) { first, _ in first }
        let scored = clusters.compactMap { cluster -> NewsRankedStory? in
            let item = cluster.lead, source = item.sourceID.flatMap { byID[$0] }
            guard item.sortDate <= context.now.addingTimeInterval(futureGrace), passesAITopicGate(item, source: source) else { return nil }
            if withinTodayWindow, item.sortDate > .distantPast,
               context.now.timeIntervalSince(item.activityDate(asOf: context.now)) > editorialClass(for: item, source: source).todayWindow { return nil }
            let (patchCount, compCount): (Int, Int) = switch cluster.shape {
            case .patchRun: (cluster.members.count, 1)
            case .multiComponentStatus(let comps): (1, max(comps.count, cluster.members.count))
            case .single, .crossSource: (1, 1)
            }
            return score(item: item, members: cluster.members, displayTitle: cluster.displayTitle, source: source,
                         distinctSourceFamilies: cluster.distinctSourceFamilies, hasOfficialAndCommentary: cluster.hasOfficialAndCommentary,
                         patchCount: patchCount, componentCount: compCount, context: context)
        }
        return sortDeterministic(scored)
    }

    static func sortDeterministic(_ stories: [NewsRankedStory]) -> [NewsRankedStory] {
        stories.sorted { $0.score != $1.score ? $0.score > $1.score : ($0.sortDate != $1.sortDate ? $0.sortDate > $1.sortDate : $0.id < $1.id) }
    }

    static func selectHero(from eligible: [NewsRankedStory]) -> NewsRankedStory? {
        guard let top = eligible.first else { return nil }
        if !top.signals.isRead { return top }
        if let unread = eligible.first(where: { !$0.signals.isRead }), top.score > 0, unread.score >= top.score * unreadHeroFloor { return unread }
        return top
    }

    static func selectDiverse(
        _ ranked: [NewsRankedStory], limit: Int, maxPerSourceFamily: Int = 1,
        maxPerAffinityGroup: Int? = nil, maxPatchRuns: Int? = nil, minPatchRunScore: Double = 35
    ) -> [NewsRankedStory] {
        guard limit > 0 else { return [] }
        var picked: [NewsRankedStory] = [], familyCounts: [String: Int] = [:], groupCounts: [ProviderAffinityGroup: Int] = [:], patchRuns = 0
        for story in ranked {
            if picked.count >= limit { break }
            if familyCounts[story.sourceFamily, default: 0] >= maxPerSourceFamily { continue }
            if let maxG = maxPerAffinityGroup, let g = story.affinityGroup, groupCounts[g, default: 0] >= maxG { continue }
            if story.isPatchRun && ((maxPatchRuns.map { patchRuns >= $0 } == true) || story.score < minPatchRunScore) { continue }
            picked.append(story)
            familyCounts[story.sourceFamily, default: 0] += 1
            if let g = story.affinityGroup { groupCounts[g, default: 0] += 1 }
            if story.isPatchRun { patchRuns += 1 }
        }
        return picked
    }
}
