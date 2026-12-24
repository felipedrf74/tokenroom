import Foundation

struct NewsStoryCluster: Equatable, Sendable, Identifiable {
    enum Shape: Equatable, Sendable {
        case single, crossSource
        case patchRun(oldestVersion: String, newestVersion: String)
        case multiComponentStatus(components: [String])
    }

    var id: String { lead.stableID }
    var lead: FeedItem
    var members: [FeedItem]
    var shape: Shape
    var distinctSourceFamilies: Int
    var displayTitle: String

    var hasOfficialAndCommentary: Bool {
        members.contains { ($0.kind ?? .officialAnnouncement) == .officialAnnouncement }
            && members.contains { $0.kind == .commentary }
    }
}

struct NewsModelNames: Equatable, Sendable {
    struct Mention: Equatable, Sendable { var name: String?; var vendor: String; var preceding: [String]; var endsPhrase: Bool }

    static let families: [String: String] = [
        "claude": "anthropic", "opus": "anthropic", "sonnet": "anthropic", "haiku": "anthropic", "fable": "anthropic", "mythos": "anthropic",
        "gpt": "openai", "gemini": "google", "grok": "x-ai", "deepseek": "deepseek", "kimi": "moonshotai", "glm": "z-ai",
        "qwen": "qwen", "llama": "meta-llama", "mistral": "mistralai", "ministral": "mistralai", "codestral": "mistralai",
        "pixtral": "mistralai", "voxtral": "mistralai", "minimax": "minimax",
    ]
    private static let claudeTiers: Set<String> = ["opus", "sonnet", "haiku", "fable", "mythos"]
    private static let standalone: Set<String> = Set(families.keys).union(["gemma", "lyria", "nemotron", "nova", "phi", "granite", "ernie", "lfm", "mimo", "muse"])
    private static let familyTiers: [String: Set<String>] = [
        "gpt": ["mini", "nano", "pro", "codex", "max", "cyber", "sol", "astra", "luna", "terra", "ultrafast", "oss", "turbo", "live", "image"],
        "o": ["mini", "pro", "high"], "claude": claudeTiers,
        "gemini": ["pro", "flash", "lite", "ultra", "nano", "omni", "live", "argon", "carbon", "hydrogen", "neon", "helium", "titanium", "decision", "image"],
        "grok": ["mini", "heavy", "multi"], "deepseek": ["pro", "mini", "flash", "terminus", "exp", "coder", "reasoner"],
        "kimi": ["turbo", "pro"], "glm": ["air", "turbo", "flash", "flashx", "prime"],
        "qwen": ["max", "plus", "flash", "coder", "omni", "vl", "prime", "turbo"], "llama": ["scout", "maverick", "guard", "instruct"],
        "mistral": ["large", "medium", "small", "nano", "flash", "nemo", "ocr"], "minimax": ["flash", "pro", "lightning"],
        "nemotron": ["nano", "super", "ultra", "lightning", "omni", "vl"], "nova": ["micro", "lite", "pro", "premier"],
        "muse": ["ember", "glimmer", "spark", "wonder"],
    ]
    private static let vendorAliases: [String: [String]] = [
        "x-ai": ["xai", "x", "ai", "spacexai", "spacexsi"], "google": ["google", "deepmind"], "z-ai": ["z", "ai", "z.ai", "zhipu"],
        "moonshotai": ["moonshot", "ai", "moonshotai"], "mistralai": ["mistral", "ai", "mistralai"],
        "meta-llama": ["meta"], "ibm-granite": ["ibm"], "bytedance-seed": ["bytedance"],
    ]

    private var vendors: [String: String] = [:], heads: [String: Int] = [:], claudeMax = 0
    init(_ models: [ModelRelease] = []) { self.init(catalog: models.map { ModelName(name: $0.name, vendor: $0.vendor) }) }
    init(catalog: [ModelName]) {
        for model in catalog {
            for w in Self.normalizedEntries(of: model.name, vendor: model.vendor) where !w.isEmpty {
                vendors[Self.key(w)] = model.vendor
                heads[w[0]] = max(heads[w[0]] ?? 0, w.count)
                let c2 = w.count >= 2 && Self.claudeTiers.contains(w[1])
                if Self.claudeTiers.contains(w[0]) || c2 { claudeMax = max(claudeMax, w.count) }
                if c2 { heads[w[1]] = max(heads[w[1]] ?? 0, w.count) }
            }
        }
    }
    static func name(of model: ModelRelease) -> String { key(normalizedEntries(of: model.name, vendor: model.vendor).first ?? []) }
    static func vendorWords(for vendor: String) -> [String] { vendorAliases[vendor.lowercased()] ?? words(in: ModelFeed.vendorNames[vendor.lowercased()] ?? vendor) }

    func mentions(in text: String, byteLimit: Int = .max) -> [Mention] {
        let words = Self.words(in: text, byteLimit: byteLimit)
        var found: [Mention] = [], index = 0
        func known(at pos: Int, cap: Int) -> ([String], Int, String)? {
            var lim = 0
            while lim < min(cap, words.count - pos), let b = words[pos + lim].utf8.first, b != 44, b != 46, b != 58, b != 37 { lim += 1 }
            for len in stride(from: lim, to: 0, by: -1) {
                let k = len == 1 ? words[pos] : len == 2 ? (words[pos] <= words[pos + 1] ? "\(words[pos]) \(words[pos + 1])" : "\(words[pos + 1]) \(words[pos])") : Self.key(words[pos..<(pos + len)])
                if let v = vendors[k] { return (Array(words[pos..<(pos + len)]), pos + len, v) }
            }
            return nil
        }
        while index < words.count {
            let h = words[index]
            let hit: ([String], Int, String, String)? = (h == "claude" && claudeMax > 0 ? known(at: index + 1, cap: claudeMax).map { ($0.0, $0.1, $0.2, "claude") } : nil)
                ?? heads[h].flatMap { known(at: index, cap: $0).map { ($0.0, $0.1, $0.2, Self.familyKey($0.0[0], $0.0.dropFirst().first)) } }
                ?? Self.builtInMatch(in: words, at: index)
            guard let hit else { index += 1; continue }
            var matched = hit.0, end = hit.1
            let tiers = Self.familyTiers[hit.3] ?? []
            while end < words.count {
                let next = words[end]
                if next == "preview" || Self.isDate(next) { end += 1 }
                else if tiers.contains(next) || Self.isSize(next) { matched.append(next); end += 1 } else { break }
            }
            let hasNum = end < words.count && !Self.isDate(words[end]) && Self.isVersion(words[end]) && !(end + 1 < words.count && words[end + 1] == "%")
            found.append(Mention(name: hasNum ? nil : Self.key(matched), vendor: hit.2, preceding: Array(words[..<index]),
                                 endsPhrase: end == words.count || words[end] == ":" || words[end] == "."))
            index = end
        }
        return found
    }

    private static func builtInMatch(in w: [String], at i: Int) -> ([String], Int, String, String)? {
        let h = w[i], next = i + 1 < w.count ? w[i + 1] : nil, third = i + 2 < w.count ? w[i + 2] : nil
        if isOSeries(h) { return ([h], i + 1, "openai", "o") }
        guard let vendor = families[h], let next else { return nil }
        let fam = familyKey(h), nextVer = !isDate(next) && isVersion(next)
        if nextVer { return h == "claude" && third.map(claudeTiers.contains) == true ? ([next, third!], i + 3, vendor, fam) : ([h, next], i + 2, vendor, fam) }
        guard familyTiers[fam]?.contains(next) == true, let third, !isDate(third), isVersion(third) else { return nil }
        return (h == "claude" ? [next, third] : [h, next, third], i + 3, vendor, fam)
    }

    private static func familyKey(_ a: String, _ b: String? = nil) -> String { claudeTiers.contains(a) || b.map(claudeTiers.contains) == true ? "claude" : isOSeries(a) ? "o" : (families[a] == "mistralai" ? "mistral" : a) }
    private static func key(_ words: some Sequence<String>) -> String { words.sorted().joined(separator: " ") }

    private static func normalizedEntries(of rawName: String, vendor: String) -> [[String]] {
        let split = rawName.range(of: ": "), body = split.map { rawName[$0.upperBound...] } ?? rawName[...]
        let clean: (Substring) -> [String] = { words(in: String($0)).filter { $0 != "preview" && !isDate($0) && ($0 == "+" || $0.first?.isLetter == true || $0.first?.isNumber == true) } }
        let vTok = words(in: split.map { String(rawName[..<$0.lowerBound]) } ?? vendor).filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        var spans = [clean(body.prefix { $0 != "(" })]
        if let o = body.firstIndex(of: "("), let c = body[o...].firstIndex(of: ")"), o < c {
            let aw = clean(body[body.index(after: o)..<c]); if aw.count >= 2, aw[0].first?.isLetter == true { spans.append(aw) }
        }
        return spans.compactMap { raw in
            var c = raw; guard !c.isEmpty else { return nil }
            if c[0] == "claude", c.count > 2, c.contains(where: claudeTiers.contains) { c.removeFirst() }
            let h = c[0], ok = isOSeries(h) || (c.count >= 2 && (standalone.contains(h) || (isVersion(h) && claudeTiers.contains(c[1])) || (h == "nano" && c[1] == "banana") || (!vTok.isEmpty && c.starts(with: vTok))))
            if !ok { c = (vTok.last == h ? vTok.dropLast() : vTok[...]) + c }
            return c.count > 1 || (c.count == 1 && isOSeries(c[0])) ? c : nil
        }
    }

    private static func words(in text: String, byteLimit: Int = .max) -> [String] {
        var out: [String] = []
        for token in NewsRanking.tokenize(text, byteLimit: byteLimit, raw: true) {
            guard token.utf8.count > 1, token.utf8.contains(where: { $0 == 45 || (48...57).contains($0) }) else { out.append(token); continue }
            let start = out.count
            for part in token.split(separator: "-") {
                if out.count > start, let major = Int(out[out.count - 1]), let minor = Int(part), major < 100, minor < 100 { out[out.count - 1] += ".\(part)"; continue }
                let letters = part.prefix { $0.isLetter }
                if letters.count > 1, part.dropFirst(letters.count).first?.isNumber == true { out.append(String(letters)); out.append(String(part.dropFirst(letters.count))) } else { out.append(String(part)) }
            }
        }
        return out
    }

    private static func isOSeries(_ w: String) -> Bool { w.utf8.count >= 2 && w.utf8.first == 111 && (49...57).contains(w.utf8[w.utf8.index(after: w.utf8.startIndex)]) && isVersion(w) }
    private static func isDate(_ w: String) -> Bool {
        let u = w.utf8, c = u.count
        if c == 8 { return w.hasPrefix("202") && u.allSatisfy { (48...57).contains($0) } }
        if c == 4, let n = Int(w) { return (2020...2029).contains(n) || ((1...12).contains(n / 100) && (1...31).contains(n % 100)) || ((23...29).contains(n / 100) && (1...12).contains(n % 100)) }
        return c == 5 && u[u.index(u.startIndex, offsetBy: 2)] == 46 && (1...12).contains(Int(w.prefix(2)) ?? 0) && (1...31).contains(Int(w.suffix(2)) ?? 0)
    }
    private static func isSize(_ w: String) -> Bool {
        guard let last = w.utf8.last, last == 98 || last == 116 else { return false }
        let s = (w.utf8.first == 97 ? w.utf8.dropFirst() : w.utf8[...]).dropLast()
        return !s.isEmpty && (48...57).contains(s.first!) && s.last! != 46 && s.allSatisfy { (48...57).contains($0) || $0 == 46 }
    }
    private static func isVersion(_ w: String) -> Bool {
        var s = w.utf8[...], cur = 0, dots = 0
        if let f = s.first, f == 118 || f == 107 || f == 109 || f == 114 || f == 111 { s = s.dropFirst() }
        if let l = s.last, l == 111 || l == 118 { s = s.dropLast() }
        guard !s.isEmpty, s.first! >= 48, s.first! <= 57, s.last! != 46 else { return false }
        for b in s {
            if b == 46 { guard cur < 100, dots == 0 else { return false }; dots = 1; cur = 0 }
            else if b >= 48 && b <= 57 { cur = cur * 10 + Int(b - 48); if cur >= 100 { return false } }
            else { return false }
        }
        return true
    }
}

enum NewsClustering {
    static let statusComponentWindow: TimeInterval = 15 * 60
    static let patchAdjacentGap: TimeInterval = 48 * 3600
    static let patchMaxSpan: TimeInterval = 7 * 86_400
    static let crossSourceWindow: TimeInterval = 72 * 3600
    static let crossSourceModelWindow: TimeInterval = 48 * 3600

    static func fold(_ items: [FeedItem], sources: [FeedSource], names: NewsModelNames = .init(), now: Date? = nil) -> [NewsStoryCluster] {
        let byID = Dictionary(sources.map { ($0.id, $0) }) { first, _ in first }
        var statusItems: [FeedItem] = [], byFamily: [String: [FeedItem]] = [:], familyOrder: [String] = [], other: [FeedItem] = []

        for item in items {
            let source = item.sourceID.flatMap { byID[$0] }
            if let now, item.sortDate > .distantPast {
                if item.sortDate > now.addingTimeInterval(NewsRanking.futureGrace) { continue }
                if now.timeIntervalSince(item.activityDate(asOf: now)) > NewsRanking.editorialClass(for: item, source: source).todayWindow { continue }
            }
            switch item.kind ?? source?.kind ?? .officialAnnouncement {
            case .officialStatus: statusItems.append(item)
            case .officialAnnouncement where source?.isCommitLog != true:
                let family = source?.sourceFamily ?? item.sourceID ?? item.source
                if byFamily[family] == nil { familyOrder.append(family) }
                byFamily[family, default: []].append(item)
            case .officialAnnouncement, .commentary: other.append(item)
            }
        }

        let stories = familyOrder.flatMap { foldPatchRuns(byFamily[$0] ?? [], names: names) }
            + other.map { NewsStoryCluster(lead: $0, members: [$0], shape: .single, distinctSourceFamilies: 1, displayTitle: $0.displayTitle) }
        return foldMultiComponentStatus(statusItems, now: now ?? .distantFuture) + foldCrossSource(stories, sourcesByID: byID, names: names)
    }

    static let launchGlueWords: Set<String> = [
        "a", "an", "the", "in", "on", "of", "to", "for", "and", "with", "introducing", "announcing", "launching", "meet", "new"
    ]

    private struct Candidate {
        var cluster: NewsStoryCluster
        var edClass: NewsEditorialClass
        var family: String
        var affinity: ProviderAffinityGroup?
        var link, primaryRef: String?
        var refs: Set<String>
        var models, titleTerms: Set<String>
        var namesAModel, isShortLinkPost, isThirdPartyAdoption: Bool
    }

    private static func authorityRank(_ ed: NewsEditorialClass) -> Int {
        switch ed { case .labBlog: 4; case .toolChangelog: 3; case .voice: 2; case .discussion: 1; case .commitLog: 0; case .status: -1 }
    }

    private static func canonicalLinkKey(_ url: URL?) -> String? {
        guard let url, !url.path.isEmpty, url.path != "/" else { return nil }
        return NewsCache.linkKey(url)
    }

    private static func foldCrossSource(_ clusters: [NewsStoryCluster], sourcesByID: [String: FeedSource], names: NewsModelNames) -> [NewsStoryCluster] {
        guard clusters.count > 1 else { return clusters }
        var passthrough: [NewsStoryCluster] = [], candidates: [Candidate] = []

        for cluster in clusters {
            if case .patchRun = cluster.shape { passthrough.append(cluster); continue }
            if case .multiComponentStatus = cluster.shape { passthrough.append(cluster); continue }
            let item = cluster.lead, source = item.sourceID.flatMap { sourcesByID[$0] }
            let edClass = NewsRanking.editorialClass(for: item, source: source)
            if edClass == .status || edClass == .commitLog { passthrough.append(cluster); continue }

            let words = NewsRanking.tokenize(item.displayTitle)
            let isBareVersion = NewsRanking.isBareVersionTitle(item, titleTokens: words)
            let mentions = names.mentions(in: item.displayTitle)
            let refs = (item.referencedURLs ?? []).compactMap(canonicalLinkKey)
            let affinity = source?.provider.map(ProviderAffinityGroup.init(provider:))
            let owners = Set(mentions.compactMap { ProviderAffinityGroup.from(vendor: $0.vendor) })
            candidates.append(Candidate(
                cluster: cluster, edClass: edClass, family: source?.sourceFamily ?? item.sourceID ?? item.source,
                affinity: affinity, link: canonicalLinkKey(item.link), primaryRef: refs.first, refs: Set(refs),
                models: Set(mentions.compactMap(\.name)),
                titleTerms: isBareVersion ? [] : Set(words.filter { ($0.count >= 4 || $0.contains(where: \.isNumber)) && !launchGlueWords.contains($0) }),
                namesAModel: !mentions.isEmpty, isShortLinkPost: edClass == .discussion || (item.displayExcerpt?.count ?? 0) < 400,
                isThirdPartyAdoption: (edClass == .labBlog || edClass == .toolChangelog) && affinity != nil && !owners.isEmpty && !owners.contains(affinity!)
            ))
        }

        candidates.sort {
            if $0.isThirdPartyAdoption != $1.isThirdPartyAdoption { return !$0.isThirdPartyAdoption }
            if authorityRank($0.edClass) != authorityRank($1.edClass) { return authorityRank($0.edClass) > authorityRank($1.edClass) }
            if ($0.cluster.lead.displayExcerpt != nil) != ($1.cluster.lead.displayExcerpt != nil) { return $0.cluster.lead.displayExcerpt != nil }
            return $0.cluster.lead.sortDate != $1.cluster.lead.sortDate ? $0.cluster.lead.sortDate > $1.cluster.lead.sortDate : $0.cluster.id < $1.cluster.id
        }

        var groups: [(lead: Candidate, members: [FeedItem], families: Set<String>, links: Set<String>)] = []
        for c in candidates {
            let matchIdx = groups.firstIndex { g in
                guard !g.families.contains(c.family) else { return false }
                if let link = c.link, g.links.contains(link) { return true }
                guard g.lead.cluster.lead.sortDate > .distantPast, c.cluster.lead.sortDate > .distantPast else { return false }
                let gap = abs(g.lead.cluster.lead.sortDate.timeIntervalSince(c.cluster.lead.sortDate))
                let sharesModel = !g.lead.models.isDisjoint(with: c.models)
                let conflicts = !sharesModel && ((!g.lead.models.isEmpty && c.namesAModel) || (!c.models.isEmpty && g.lead.namesAModel))
                guard gap <= crossSourceWindow, !conflicts else { return false }
                let linked = (!c.refs.isEmpty && !c.refs.isDisjoint(with: g.links)
                    && (sharesModel || (c.isShortLinkPost && c.primaryRef.map(g.links.contains) == true) || g.lead.namesAModel || !g.lead.titleTerms.isDisjoint(with: c.titleTerms)))
                    || c.link.map { g.lead.refs.contains($0) && (sharesModel || (g.lead.isShortLinkPost && g.lead.primaryRef == $0) || c.namesAModel || !g.lead.titleTerms.isDisjoint(with: c.titleTerms)) } == true
                if linked { return true }
                guard gap <= crossSourceModelWindow, !g.lead.isThirdPartyAdoption, !c.isThirdPartyAdoption else { return false }
                let leadOff = g.lead.edClass == .labBlog || g.lead.edClass == .toolChangelog, candOff = c.edClass == .labBlog || c.edClass == .toolChangelog
                if sharesModel { return (leadOff && !candOff) || (leadOff && candOff && g.lead.affinity != nil && g.lead.affinity == c.affinity) }
                if leadOff && candOff && g.lead.affinity != nil && g.lead.affinity == c.affinity && !(g.lead.namesAModel && c.namesAModel) {
                    let shorter = g.lead.titleTerms.count <= c.titleTerms.count ? g.lead.titleTerms : c.titleTerms
                    let longer = g.lead.titleTerms.count <= c.titleTerms.count ? c.titleTerms : g.lead.titleTerms
                    return shorter.count <= 2 && shorter.isSubset(of: longer) && shorter.contains { $0.first?.isLetter == true && NewsModelNames.families[$0] == nil }
                }
                return false
            }
            if let idx = matchIdx {
                groups[idx].members.append(contentsOf: c.cluster.members)
                groups[idx].families.insert(c.family)
                if let link = c.link { groups[idx].links.insert(link) }
            } else {
                groups.append((c, c.cluster.members, [c.family], c.link.map { [$0] } ?? []))
            }
        }
        return passthrough + groups.map { g in
            g.members.count > 1
                ? NewsStoryCluster(lead: g.lead.cluster.lead, members: g.members, shape: .crossSource, distinctSourceFamilies: g.families.count, displayTitle: g.lead.cluster.displayTitle)
                : g.lead.cluster
        }
    }

    static func stripComponentPrefix(_ title: String) -> (component: String?, stripped: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { return (nil, trimmed) }
        let comp = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = String(trimmed[trimmed.index(after: close)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (!comp.isEmpty && !rest.isEmpty) ? (comp, rest) : (nil, trimmed)
    }

    static func isBetterStatusCopy(_ copy: FeedItem, than winner: FeedItem) -> Bool {
        let copyIsActive = NewsStatusParser.state(of: copy) == .active, winnerIsActive = NewsStatusParser.state(of: winner) == .active
        if copyIsActive != winnerIsActive, stripComponentPrefix(copy.title).component != stripComponentPrefix(winner.title).component { return copyIsActive }
        return copy.activityDate(asOf: .distantFuture) > winner.activityDate(asOf: .distantFuture)
    }

    private static func foldMultiComponentStatus(_ items: [FeedItem], now: Date) -> [NewsStoryCluster] {
        var bySource: [String: [FeedItem]] = [:], order: [String] = []
        for item in items {
            let key = item.sourceID ?? item.source
            if bySource[key] == nil { order.append(key) }
            bySource[key, default: []].append(item)
        }
        return order.flatMap { key -> [NewsStoryCluster] in
            let sorted = (bySource[key] ?? []).sorted {
                let lhs = $0.activityDate(asOf: now), rhs = $1.activityDate(asOf: now)
                if lhs != rhs { return lhs > rhs }
                if $0.sortDate != $1.sortDate { return $0.sortDate > $1.sortDate }
                if ($0.displayExcerpt?.count ?? 0) != ($1.displayExcerpt?.count ?? 0) { return ($0.displayExcerpt?.count ?? 0) > ($1.displayExcerpt?.count ?? 0) }
                return $0.stableID < $1.stableID
            }
            var buckets: [(lead: FeedItem, stripped: String, norm: String, state: NewsIncidentState, hadBracket: Bool, members: [FeedItem], components: [String])] = []
            for item in sorted {
                let (comp, stripped) = stripComponentPrefix(item.displayTitle)
                let norm = stripped.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let state = NewsStatusParser.state(of: item)
                if let idx = buckets.firstIndex(where: {
                    $0.state == state && abs($0.lead.sortDate.timeIntervalSince(item.sortDate)) <= statusComponentWindow
                        && ($0.lead.id == item.id || (($0.hadBracket || comp != nil) && $0.norm == norm))
                }) {
                    buckets[idx].members.append(item)
                    if let comp, !buckets[idx].components.contains(comp) { buckets[idx].components.append(comp) }
                    if comp != nil { buckets[idx].hadBracket = true }
                } else {
                    buckets.append((item, stripped, norm, state, comp != nil, [item], comp.map { [$0] } ?? []))
                }
            }
            return buckets.map { b in
                b.members.count >= 2
                    ? NewsStoryCluster(lead: b.lead, members: b.members, shape: .multiComponentStatus(components: b.components), distinctSourceFamilies: 1, displayTitle: "\(b.stripped) (\(max(b.components.count, b.members.count)) components)")
                    : NewsStoryCluster(lead: b.lead, members: [b.lead], shape: .single, distinctSourceFamilies: 1, displayTitle: b.lead.displayTitle)
            }
        }
    }

    private static func patchCandidate(for item: FeedItem, names: NewsModelNames) -> (item: FeedItem, version: String, semver: NewsRanking.Semver)? {
        guard item.title.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) || item.link != nil,
              let ver = NewsRanking.fastReleaseVersion(of: item), let sv = NewsRanking.parseSemver(ver),
              sv.prerelease == nil, sv.patch > 0, !FeedParser.isPrerelease(item.title)
        else { return nil }
        let title = item.displayTitle, excerpt = item.displayExcerpt ?? ""
        guard NewsRanking.nonVersionTitleWordCount(titleTokens: NewsRanking.tokenize(title), source: item.source) < 3,
              !NewsRanking.isFeatureRelease(excerpt: excerpt), !NewsRanking.hasSubstantivePatchSignal(title: title, excerpt: excerpt, names: names)
        else { return nil }
        return (item, ver, sv)
    }

    private static func foldPatchRuns(_ items: [FeedItem], names: NewsModelNames) -> [NewsStoryCluster] {
        typealias Patch = (item: FeedItem, version: String, semver: NewsRanking.Semver)
        func isHigher(_ a: NewsRanking.Semver, than b: NewsRanking.Semver) -> Bool { (a.major, a.minor, a.patch) > (b.major, b.minor, b.patch) }
        let sorted = items.map { (item: $0, patch: patchCandidate(for: $0, names: names)) }.sorted {
            if $0.item.sortDate != $1.item.sortDate { return $0.item.sortDate > $1.item.sortDate }
            if let a = $0.patch?.semver, let b = $1.patch?.semver, a != b { return isHigher(a, than: b) }
            if ($0.patch == nil) != ($1.patch == nil) { return $0.patch == nil }
            return $0.item.stableID < $1.item.stableID
        }
        var clusters: [NewsStoryCluster] = [], run: [Patch] = []
        func flush() {
            if run.count >= 2, let newest = run.first,
               let lowest = run.min(by: { isHigher($1.semver, than: $0.semver) })?.version, let highest = run.max(by: { isHigher($1.semver, than: $0.semver) })?.version {
                clusters.append(.init(lead: newest.item, members: run.map(\.item), shape: .patchRun(oldestVersion: lowest, newestVersion: highest),
                                      distinctSourceFamilies: 1, displayTitle: "\(newest.item.source) \(lowest)\u{2013}\(highest) (\(run.count) patches)"))
            } else if let single = run.first {
                clusters.append(.init(lead: single.item, members: [single.item], shape: .single, distinctSourceFamilies: 1, displayTitle: single.item.displayTitle))
            }
            run.removeAll(keepingCapacity: true)
        }
        for (item, patch) in sorted {
            guard let cand = patch else {
                flush()
                clusters.append(.init(lead: item, members: [item], shape: .single, distinctSourceFamilies: 1, displayTitle: item.displayTitle))
                continue
            }
            if let newest = run.first, let prev = run.last,
               newest.semver.major == cand.semver.major, newest.semver.minor == cand.semver.minor,
               cand.item.sortDate > .distantPast, prev.item.sortDate > .distantPast,
               (0...patchAdjacentGap).contains(prev.item.sortDate.timeIntervalSince(cand.item.sortDate)),
               (0...patchMaxSpan).contains(newest.item.sortDate.timeIntervalSince(cand.item.sortDate)) {
                run.append(cand)
            } else { flush(); run.append(cand) }
        }
        flush()
        return clusters
    }
}
