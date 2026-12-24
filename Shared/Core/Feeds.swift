import Foundation

struct ModelName: Codable, Equatable, Sendable {
    var name: String
    var vendor: String
}

struct ModelRelease: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var vendor: String
    var created: Date
    var contextLength: Int?
    var promptPrice: Double?
    var completionPrice: Double?
    var expires: Date?
    var firstSeenAt: Date? = nil

    var newsDate: Date { firstSeenAt ?? created }
}

enum ModelFeed {
    static let url = URL(string: "https://openrouter.ai/api/v1/models")!

    static let newestLimit = 50

    static let id = "openrouter-models"

    static let defaultVendors: Set<String> = ["anthropic", "openai", "x-ai", "google", "z-ai", "moonshotai", "minimax", "deepseek"]

    static let vendorNames: [String: String] = [
        "anthropic": "Anthropic", "openai": "OpenAI", "x-ai": "xAI", "google": "Google", "z-ai": "Z.ai",
        "moonshotai": "Moonshot AI", "minimax": "MiniMax", "deepseek": "DeepSeek",
    ]

    static func releases(from data: Data) throws -> [ModelRelease] {
        try catalog(from: data).releases
    }

    static func catalog(from data: Data) throws -> (releases: [ModelRelease], names: [ModelName]) {
        let root = try JSONFlex.object(from: data)
        guard let items = JSONFlex.array(root["data"]) else { throw ProviderError.parse }
        var byID: [String: (release: ModelRelease, isBase: Bool)] = [:]
        var hasValidRecord = items.isEmpty
        for item in items {
            guard let model = JSONFlex.dictionary(item),
                  let rawID = JSONFlex.string(model["id"]),
                  let created = catalogDate(model["created"])
            else { continue }
            let parts = rawID.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let id = parts.first, !id.isEmpty else { continue }
            let variant = parts.count > 1 ? parts[1] : nil
            let slug = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard slug.count == 2, !slug[0].isEmpty, !slug[1].isEmpty,
                  created.timeIntervalSince1970.isFinite else { continue }
            hasValidRecord = true
            guard !id.hasPrefix("~"), !id.hasSuffix("-latest"),
                  !["openrouter", "stealth"].contains(String(slug[0]))
            else { continue }
            var name = JSONFlex.string(model["name"]) ?? id
            if let variant, name.lowercased().hasSuffix(" (\(variant.lowercased()))") {
                name = String(name.dropLast(variant.count + 3))
            }
            let pricing = JSONFlex.dictionary(model["pricing"])
            let release = ModelRelease(
                id: id,
                name: name,
                vendor: String(slug[0]),
                created: created,
                contextLength: contextLength(model["context_length"]),
                promptPrice: pricePerMillion(pricing?["prompt"]),
                completionPrice: pricePerMillion(pricing?["completion"]),
                expires: catalogDate(model["expiration_date"])
            )
            if byID[id] == nil || (variant == nil && byID[id]?.isBase == false) {
                byID[id] = (release, variant == nil)
            }
        }
        guard hasValidRecord else { throw ProviderError.parse }
        let newestFirst = byID.values.map(\.release).sorted { $0.created != $1.created ? $0.created > $1.created : $0.id < $1.id }
        let releases = Array(newestFirst.prefix(newestLimit)) + newestFirst.dropFirst(newestLimit).filter { $0.expires != nil }
        var seen = Set<String>()
        let names = newestFirst.compactMap { r -> ModelName? in
            seen.insert("\(r.vendor)|\(r.name)").inserted ? ModelName(name: r.name, vendor: r.vendor) : nil
        }
        return (releases, names)
    }

    private static func contextLength(_ raw: Any?) -> Int? {
        guard let value = JSONFlex.number(raw), value.isFinite, value >= 0 else { return nil }
        return Int(exactly: value)
    }

    private static func catalogDate(_ raw: Any?) -> Date? {
        guard let date = JSONFlex.date(raw), date.timeIntervalSince1970.isFinite,
              (0...253_402_300_799).contains(date.timeIntervalSince1970) else { return nil }
        return date
    }

    private static func pricePerMillion(_ raw: Any?) -> Double? {
        guard let value = JSONFlex.number(raw), value.isFinite, value >= 0 else { return nil }
        let scaled = value * 1_000_000
        guard scaled.isFinite, scaled <= Double.greatestFiniteMagnitude / 1000 else { return nil }
        return scaled
    }
}

struct ModelFeedState: Codable, Equatable, Sendable {
    var newestSeen: Date?
    var seenIDs: [String] = []

    static let memory = 500

    mutating func takeNew(from releases: [ModelRelease], following vendors: Set<String>) -> [ModelRelease] {
        guard !releases.isEmpty else { return [] }
        let seen = Set(seenIDs)
        defer {
            seenIDs = Array((releases.map(\.id) + seenIDs).uniqued().prefix(Self.memory))
            newestSeen = max(newestSeen ?? .distantPast, releases.map(\.created).max() ?? .distantPast)
        }
        guard let newestSeen else { return [] }
        return releases.filter { release in
            vendors.contains(release.vendor) && !seen.contains(release.id) && release.created > newestSeen.addingTimeInterval(-86_400)
        }
    }
}

struct FeedItem: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var link: URL?
    var published: Date?
    var source: String
    var alsoIn: String? = nil

    var sourceID: String? = nil
    var kind: NewsSourceKind? = nil
    var publisherPublishedAt: Date? = nil
    var updatedAt: Date? = nil
    var firstSeenAt: Date? = nil
    var excerpt: String? = nil
    var excerptIsPlainText: Bool? = nil
    var categories: [String]? = nil
    var referencedURLs: [URL]? = nil
    var canonicalID: String? = nil
    var aliases: Set<String>? = nil
    struct StatusUpdate: Codable, Equatable, Sendable {
        var date: Date?
        var excerpt: String?
    }
    var observedUpdates: [StatusUpdate]? = nil
    var stableID: String { canonicalID ?? "\(sourceID ?? source)|\(id)" }
    var aliasIDs: Set<String> { (aliases ?? []).union(["\(sourceID ?? source)|\(id)"]) }
    var newsDate: Date? { firstSeenAt ?? published }
    var sortDate: Date { publisherPublishedAt ?? updatedAt ?? published ?? .distantPast }

    func activityDate(asOf now: Date) -> Date {
        guard kind == .officialStatus, let updatedAt, updatedAt <= now.addingTimeInterval(NewsRanking.futureGrace) else { return sortDate }
        return max(sortDate, updatedAt)
    }

    private static let trailingPRRegex = try! NSRegularExpression(pattern: #"\s*\(#\d+\)$"#)
    private static let bareVersionRegex = try! NSRegularExpression(pattern: #"^v?\d+(\.\d+)+([-+.][0-9A-Za-z.]+)?$"#)
    private static let spaceVVersionRegex = try! NSRegularExpression(pattern: #"\sv(?=\d)"#)

    var displayTitle: String {
        let named = namedTitle
        guard named.hasSuffix(")") else { return named }
        let range = NSRange(named.startIndex..<named.endIndex, in: named)
        return Self.trailingPRRegex.stringByReplacingMatches(in: named, range: range, withTemplate: "")
    }

    private var namedTitle: String {
        guard let first = title.utf8.first, (first >= 48 && first <= 57) || first == 118 else { return title }
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        return Self.bareVersionRegex.firstMatch(in: title, range: range) != nil ? "\(source) \(title)" : title
    }

    var duplicateKey: String {
        let lower = namedTitle.lowercased()
        guard lower.contains(" v") else { return lower }
        let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        return Self.spaceVVersionRegex.stringByReplacingMatches(in: lower, range: range, withTemplate: " ")
    }
}

struct FeedSource: Sendable, Identifiable, Equatable {
    var id: String
    var name: String
    var url: URL
    var provider: Provider?
    var skipsPrereleases = false
    var linkContains: String? = nil
    var skipsTitlePrefixes: [String] = []
    var requiresCategory: [String] = []
    var requiresAITopic = false
    var sizeLimit = FeedParser.sizeLimit
    var partOf: String? = nil
    var isCommitLog = false
    var titleFoldGroup: String? = nil

    var startsOnForUpgraders = true

    var kind: NewsSourceKind = .officialAnnouncement
    var suppressesRepeatedTitles: Bool { kind == .officialAnnouncement && !isCommitLog }
    var datesEntriesByUpdate: Bool { url.path.hasSuffix("/releases.atom") || isCommitLog }

    var itemSource: String {
        partOf.flatMap { id in Self.catalog.first { $0.id == id }?.name } ?? name
    }

    func matchesCategory(_ item: FeedItem) -> Bool {
        guard !requiresCategory.isEmpty else { return true }
        let wanted = Set(requiresCategory.map { $0.lowercased() })
        if let categories = item.categories, !categories.isEmpty {
            return categories.contains { wanted.contains($0.lowercased()) }
        }
        let lowerTitle = item.title.lowercased()
        return wanted.contains { lowerTitle.contains($0) }
    }

    static var toggles: [FeedSource] {
        catalog.filter { $0.partOf == nil }
    }

    static let catalog: [FeedSource] = [
        FeedSource(id: "claude-code", name: "Claude Code", url: URL(string: "https://code.claude.com/docs/en/changelog/rss.xml")!, provider: .claude),
        FeedSource(id: "claude-code-releases", name: "Claude Code releases", url: URL(string: "https://github.com/anthropics/claude-code/releases.atom")!, provider: .claude, skipsPrereleases: true, partOf: "claude-code"),
        FeedSource(id: "claude-agent-sdk", name: "Claude Agent SDK", url: URL(string: "https://github.com/anthropics/claude-agent-sdk-python/releases.atom")!, provider: .claude, skipsPrereleases: true),
        FeedSource(id: "claude-skills", name: "Claude Skills", url: URL(string: "https://github.com/anthropics/skills/commits/main.atom")!, provider: .claude, isCommitLog: true),
        FeedSource(id: "openai-news", name: "OpenAI", url: URL(string: "https://openai.com/news/rss.xml")!, provider: .openai),
        FeedSource(id: "codex-releases", name: "Codex", url: URL(string: "https://github.com/openai/codex/releases.atom")!, provider: .openai, skipsPrereleases: true),
        FeedSource(id: "gemini", name: "Google Gemini", url: URL(string: "https://blog.google/products-and-platforms/products/gemini/rss/")!, provider: .antigravity, titleFoldGroup: "google"),
        FeedSource(id: "gemini-cli", name: "Gemini CLI", url: URL(string: "https://github.com/google-gemini/gemini-cli/releases.atom")!, provider: .antigravity, skipsPrereleases: true),
        FeedSource(id: "deepmind", name: "Google DeepMind", url: URL(string: "https://deepmind.google/blog/rss.xml")!, provider: .antigravity, titleFoldGroup: "google"),
        FeedSource(id: "copilot", name: "GitHub Copilot", url: URL(string: "https://github.blog/changelog/label/copilot/feed/")!, provider: .copilot, requiresCategory: ["Copilot"]),
        FeedSource(id: "copilot-cli", name: "Copilot CLI", url: URL(string: "https://github.com/github/copilot-cli/releases.atom")!, provider: .copilot, skipsPrereleases: true),
        FeedSource(id: "cursor", name: "Cursor", url: URL(string: "https://cursor.com/changelog/rss.xml")!, provider: .cursor),
        FeedSource(id: "devin", name: "Devin", url: URL(string: "https://docs.devin.ai/desktop/changelog/rss.xml")!, provider: .devin),
        FeedSource(id: "zai", name: "Z.ai", url: URL(string: "https://docs.z.ai/release-notes/new-released/rss.xml")!, provider: .zai),
        FeedSource(id: "kimi-code", name: "Kimi Code", url: URL(string: "https://github.com/MoonshotAI/kimi-code/releases.atom")!, provider: .kimiCode, skipsPrereleases: true),
        FeedSource(id: "opencode", name: "OpenCode", url: URL(string: "https://github.com/anomalyco/opencode/releases.atom")!, provider: .opencodeGo, skipsPrereleases: true, skipsTitlePrefixes: ["github-v", "PR #"]),
        FeedSource(id: "openrouter", name: "OpenRouter", url: URL(string: "https://openrouter.ai/blog/feed.xml")!, provider: .openrouter, linkContains: "/blog/announcements/"),
        FeedSource(id: "codex-changelog", name: "ChatGPT & Codex", url: URL(string: "https://learn.chatgpt.com/docs/changelog/rss.xml")!, provider: .openai, linkContains: "#codex-", sizeLimit: 8 * 1024 * 1024),
        FeedSource(id: "antigravity-blog", name: "Antigravity", url: URL(string: "https://antigravity.google/blog/rss.xml")!, provider: .antigravity),
        FeedSource(id: "antigravity-cli", name: "Antigravity CLI", url: URL(string: "https://github.com/google-antigravity/antigravity-cli/releases.atom")!, provider: .antigravity, skipsPrereleases: true),
        FeedSource(id: "minimax-code", name: "MiniMax Code", url: URL(string: "https://github.com/MiniMax-AI/minimax-code/releases.atom")!, provider: .minimax, skipsPrereleases: true),
        FeedSource(id: "mistral-news", name: "Mistral AI", url: URL(string: "https://mistral.ai/rss.xml")!, provider: nil, startsOnForUpgraders: false),
        FeedSource(id: "ollama-blog", name: "Ollama", url: URL(string: "https://ollama.com/blog/rss.xml")!, provider: nil, startsOnForUpgraders: false),
    ]
}

enum FeedParser {
    static let itemLimit = 30
    static let sizeLimit = 2 * 1024 * 1024

    static func items(from data: Data, source: FeedSource) -> [FeedItem] {
        read(data, source: source).items
    }

    static func read(_ data: Data, source: FeedSource) -> (items: [FeedItem], isComplete: Bool, entries: Int, isFeed: Bool) {
        let delegate = FeedXMLDelegate(source: source)
        let parser = XMLParser(data: data.prefix(source.sizeLimit))
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        let parsed = parser.parse()
        var titles = Set<String>()
        var updates = Set<String>()
        let items = delegate.items
            .map { item in source.isCommitLog ? withWholeWords(item) : item }
            .filter { !source.skipsPrereleases || !isPrerelease($0.title) }
            .filter { source.matchesCategory($0) }
            .filter { item in source.linkContains.map { item.link?.absoluteString.contains($0) == true } ?? true }
            .filter { item in !source.skipsTitlePrefixes.contains { item.title.lowercased().hasPrefix($0.lowercased()) } }
            .filter { !source.suppressesRepeatedTitles || titles.insert($0.title.lowercased()).inserted }
            .filter { item in !source.isCommitLog || dailyUpdateKey(item).map { updates.insert($0).inserted } ?? true }
            .prefix(itemLimit)
        return (Array(items), parsed && delegate.isFeed && data.count <= source.sizeLimit, delegate.items.count, delegate.isFeed)
    }

    static func parseSingleItem(_ wrappedXML: Data, source: FeedSource) -> (item: FeedItem?, isValid: Bool) {
        let delegate = FeedXMLDelegate(source: source, skipExcerpt: true)
        let parser = XMLParser(data: wrappedXML)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        let parsed = parser.parse()
        return (delegate.items.first, parsed && delegate.isFeed)
    }

    static func withWholeWords(_ item: FeedItem) -> FeedItem {
        var item = item
        item.title = wholeWords(item.title)
        return item
    }

    static func wholeWords(_ title: String) -> String {
        guard title.hasSuffix("…") else { return title }
        var kept = title.dropLast()
        if let last = kept.last, !last.isWhitespace, let space = kept.lastIndex(where: \.isWhitespace) {
            kept = kept[..<space]
        }
        let trimmed = kept.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ",;:-–—")))
        return trimmed.isEmpty ? title : trimmed + "…"
    }

    static func dailyUpdateKey(_ item: FeedItem) -> String? {
        guard let date = item.updatedAt ?? item.publisherPublishedAt ?? item.published,
              let update = item.title.range(of: #"(?i)^update\s+"#, options: .regularExpression)
        else { return nil }
        var thing = item.title[update.upperBound...]
        if let end = thing.range(of: #":|\s[-–—]\s"#, options: .regularExpression) { thing = thing[..<end.lowerBound] }
        let words = thing
            .replacingOccurrences(of: #"\(#\d+\)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^\s*the\s+"#, with: "", options: .regularExpression)
            .lowercased()
            .split { $0.isWhitespace || $0 == "…" }
        guard !words.isEmpty else { return nil }
        let day = Calendar.gregorianUTC.dateComponents([.year, .month, .day], from: date)
        return "update \(words.joined(separator: " ")) \(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)"
    }

    static func webLink(_ text: String, feed: URL) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let url = URL(string: text, relativeTo: feed)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    static func cleanTitle(_ title: String) -> String {
        title.replacingOccurrences(of: #"^@[^/\s]+/[^@\s]+@"#, with: "", options: .regularExpression)
    }

    private static let prereleaseRegex = try! NSRegularExpression(
        pattern: #"(?i)((-|\s)(alpha|beta|rc)|[-.](nightly|preview|canary|dev|next|snapshot))(\b|\.|\d)|\d+\.\d+\.\d+-\d+(\.\d+)*\b"#
    )

    static func isPrerelease(_ title: String) -> Bool {
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        return prereleaseRegex.firstMatch(in: title, range: range) != nil
    }

    private static let htmlTag = #"(?i)</?(?:a|abbr|b|big|br|cite|code|del|div|em|font|h[1-6]|hr|i|img|ins|kbd|li|mark|ol|p|pre|q|small|span|strong|sub|sup|time|tt|u|ul|var|wbr)(?:\s[^<>]*)?/?>"#

    static func excerptRepeatsTitle(_ excerpt: String, title: String) -> Bool {
        let normalizedExcerpt = comparableTitlePiece(excerpt)
        let normalizedTitle = comparableTitlePiece(title)
        guard !normalizedExcerpt.isEmpty, !normalizedTitle.isEmpty else { return false }
        if normalizedExcerpt == normalizedTitle { return true }
        guard excerpt.count <= 80, normalizedExcerpt.count < normalizedTitle.count else { return false }
        return normalizedTitle.hasSuffix(normalizedExcerpt) || normalizedTitle.hasPrefix(normalizedExcerpt)
    }

    private static func comparableTitlePiece(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    private static let hrefRegex = try! NSRegularExpression(pattern: #"(?i)<a\b[^>]*\bhref\s*=\s*(?:"([^"]+)"|'([^']+)')"#)

    static func extractReferencedURLs(fromHTML html: String, feed: URL, itemLink: URL?, limit: Int = 5) -> [URL] {
        guard !html.isEmpty else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let rawHrefs = hrefRegex.matches(in: html, range: range).compactMap { match -> String? in
            for group in 1...2 {
                let nsRange = match.range(at: group)
                if nsRange.location != NSNotFound, let swiftRange = Range(nsRange, in: html) {
                    return String(html[swiftRange])
                }
            }
            return nil
        }
        return filterReferencedURLs(rawHrefs, feed: feed, itemLink: itemLink, limit: limit)
    }

    static func filterReferencedURLs(_ rawHrefs: [String], feed: URL, itemLink: URL?, limit: Int = 5) -> [URL] {
        let sourceHost = normalizedHost(of: feed)
        let itemHost = itemLink.flatMap(normalizedHost(of:))
        var seen = Set<String>()
        var result: [URL] = []
        for raw in rawHrefs {
            let decoded = raw.replacingOccurrences(of: "&amp;", with: "&")
            guard let url = webLink(decoded, feed: feed),
                  url.scheme?.lowercased() == "https",
                  let host = normalizedHost(of: url),
                  host != sourceHost,
                  host != itemHost,
                  !url.path.isEmpty,
                  url.path != "/"
            else { continue }
            let key = NewsCache.linkKey(url)
            if seen.insert(key).inserted {
                result.append(url)
                if result.count >= limit { break }
            }
        }
        return result
    }

    private static func normalizedHost(of url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: htmlTag, with: " ", options: .regularExpression)
        if text.contains("&") {
            for (entity, character) in namedEntities {
                text = text.replacingOccurrences(of: entity, with: character)
            }
            text = decodeNumericEntities(text).replacingOccurrences(of: "&amp;", with: "&")
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let namedEntities = [
        "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&nbsp;": " ",
        "&mdash;": "\u{2014}", "&ndash;": "\u{2013}", "&hellip;": "\u{2026}",
        "&lsquo;": "\u{2018}", "&rsquo;": "\u{2019}", "&ldquo;": "\u{201C}", "&rdquo;": "\u{201D}",
        "&laquo;": "\u{00AB}", "&raquo;": "\u{00BB}", "&middot;": "\u{00B7}", "&bull;": "\u{2022}",
        "&copy;": "\u{00A9}", "&reg;": "\u{00AE}", "&trade;": "\u{2122}",
    ]

    static func plainExcerptText(_ html: String) -> String {
        var text = html
        for pattern in [#"(?is)<!--.*?-->"#, #"(?is)<(head|script|style)\b[^>]*>.*?</\1\s*>"#,
                        #"(?is)<!doctype[^>]*>"#,
                        #"(?i)</?(?:html|body|head|meta|link|section|article|header|footer|nav|aside|main|figure|figcaption|blockquote|table|thead|tbody|tfoot|tr|td|th|dl|dt|dd|video|audio|source|picture|button|form|input|label|script|style)(?:\s[^<>]*)?/?>"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return plainText(text)
    }

    static func decodeNumericEntities(_ text: String) -> String {
        guard text.contains("&#") else { return text }
        var result = ""
        var rest = Substring(text)
        while let range = rest.range(of: #"&#[xX]?[0-9a-fA-F]+;"#, options: .regularExpression) {
            result += rest[..<range.lowerBound]
            let body = rest[range].dropFirst(2).dropLast()
            let value = body.first == "x" || body.first == "X" ? UInt32(body.dropFirst(), radix: 16) : UInt32(body, radix: 10)
            if let value, let scalar = Unicode.Scalar(value) {
                result.unicodeScalars.append(scalar)
            } else {
                result += rest[range]
            }
            rest = rest[range.upperBound...]
        }
        return result + rest
    }

    static func newestStatusUpdate(in text: String) -> Date? {
        guard let updates = text.range(of: "Updates:") else { return nil }
        let range = NSRange(updates.upperBound..<text.endIndex, in: text)
        return updateStamp.matches(in: text, range: range).compactMap { Range($0.range, in: text).flatMap { date(String(text[$0])) } }.max()
    }

    private static let updateStamp = try! NSRegularExpression(pattern: #"[A-Z][a-z]{2}, \d{1,2} [A-Z][a-z]{2} \d{4} \d{2}:\d{2}:\d{2} GMT"#)

    static func date(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let iso = JSONFlex.parseISO(trimmed) {
            return iso
        }
        return dateFormatters.date(from: trimmed)
    }

    private static let dateFormatters = FeedDateFormatters(formats: [
        "EEE, dd MMM yy HH:mm:ss Z", "EEE, dd MMM yy HH:mm:ss zzz", "EEE, dd MMM yy HH:mm Z", "EEE, dd MMM yy HH:mm zzz",
        "dd MMM yy HH:mm:ss Z", "dd MMM yy HH:mm Z",
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm",
        "yyyy-MM-dd HH:mm:ssXXXXX", "yyyy-MM-dd HH:mm:ss",
    ])
}

final class FeedDateFormatters: @unchecked Sendable {
    private let lock = NSLock()
    private let formatters: [DateFormatter]

    init(formats: [String]) {
        formatters = formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            return formatter
        }
    }

    func date(from text: String) -> Date? {
        lock.withLock {
            for formatter in formatters {
                if let date = formatter.date(from: text) {
                    return date
                }
            }
            return nil
        }
    }
}

private struct BoundedText {
    let limit: Int
    private(set) var text = ""
    private var count = 0

    init(limit: Int) { self.limit = limit }

    var isEmpty: Bool { text.isEmpty }
    var isFull: Bool { count >= limit }

    mutating func append(_ string: String) {
        guard !isFull else { return }
        let room = string.prefix(limit - count)
        text += room
        count += room.count
    }

    mutating func separate() {
        if !isEmpty, !isFull, text.last?.isWhitespace == false { append(" ") }
    }

    mutating func reset() {
        text = ""
        count = 0
    }
}

private final class FeedXMLDelegate: NSObject, XMLParserDelegate {
    let source: FeedSource
    let skipExcerpt: Bool
    var items: [FeedItem] = []
    private(set) var isFeed = false
    private var path: [String] = []
    private var depth: Int?
    private var element = ""
    private var title = ""
    private var link: String?
    private var identifier = ""
    private var published = ""
    private var updated = ""
    private var summaryExcerpt = ""
    private var contentExcerpt = ""
    private var excerptCandidate = BoundedText(limit: 2000)
    private var rawLinkHTML = BoundedText(limit: 16_000)
    private var xhtmlHrefs: [String] = []
    private var categories: [String] = []
    private var categoryBuffer = ""
    private var capturesExcerpt = false
    private var excerptIsXMLText = false
    private var suppressedExcerptDepth: Int?

    init(source: FeedSource, skipExcerpt: Bool = false) {
        self.source = source
        self.skipExcerpt = skipExcerpt
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let localName = String(name.split(separator: ":").last ?? Substring(name))
        path.append(localName)
        if path == ["feed"] || path == ["rss", "channel"] { isFeed = true }
        guard let current = depth else {
            if path == ["rss", "channel", "item"] || path == ["feed", "entry"] {
                depth = 0
                title = ""
                link = nil
                identifier = ""
                published = ""
                updated = ""
                summaryExcerpt = ""
                contentExcerpt = ""
                excerptCandidate.reset()
                rawLinkHTML.reset()
                xhtmlHrefs = []
                categories = []
                categoryBuffer = ""
                capturesExcerpt = false
                suppressedExcerptDepth = nil
            }
            return
        }
        depth = current + 1
        if current == 0 {
            element = name == "dc:date" || name == "content:encoded" ? name : localName
            let isSummaryField = element == "description" || element == "summary"
            let isContentField = element == "content" || element == "content:encoded"
            capturesExcerpt = !skipExcerpt && ((isSummaryField && summaryExcerpt.isEmpty) || (isContentField && contentExcerpt.isEmpty))
            excerptCandidate.reset()
            excerptIsXMLText = path.first == "feed" && ["text", "xhtml"].contains(attributes["type"] ?? "text")
            if localName == "category" {
                categoryBuffer = ""
                if let label = attributes["label"]?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                    appendCategory(label)
                } else if let term = attributes["term"]?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty {
                    appendCategory(term)
                }
            }
        } else {
            if isExcerpt {
                excerptIsXMLText = true
                if suppressedExcerptDepth == nil, ["head", "script", "style"].contains(localName.lowercased()) { suppressedExcerptDepth = current + 1 }
                if suppressedExcerptDepth == nil, localName.lowercased() == "a", let href = attributes["href"], xhtmlHrefs.count < 20 {
                    xhtmlHrefs.append(href)
                }
            }
            appendMarkupBoundary()
        }
        if current == 0, localName == "link", let href = attributes["href"], (attributes["rel"] ?? "alternate") == "alternate" {
            link = href
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        append(String(decoding: block, as: UTF8.self))
    }

    private func appendCategory(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !categories.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        categories.append(trimmed)
    }

    private func append(_ string: String) {
        guard let depth, depth >= 1 else { return }
        if element == "title" { title += string; return }
        if isExcerpt {
            guard suppressedExcerptDepth == nil else { return }
            rawLinkHTML.append(string)
            excerptCandidate.append(string)
            return
        }
        guard depth == 1 else { return }
        switch element {
        case "link": link = (link ?? "") + string.trimmingCharacters(in: .whitespacesAndNewlines)
        case "guid", "id": identifier += string
        case "pubDate", "published", "dc:date": published += string
        case "updated": updated += string
        case "category": categoryBuffer += string
        default: break
        }
    }

    private var isExcerpt: Bool { capturesExcerpt && ["description", "summary", "content", "content:encoded"].contains(element) }
    private func appendMarkupBoundary() {
        if element == "title", !title.isEmpty, title.last?.isWhitespace == false { title += " " }
        if isExcerpt, suppressedExcerptDepth == nil { excerptCandidate.separate() }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { path.removeLast() }
        guard let current = depth else { return }
        guard current == 0 else {
            if current == 1 {
                if element == "category" {
                    appendCategory(categoryBuffer)
                    categoryBuffer = ""
                }
                if isExcerpt {
                    let clean = excerptIsXMLText
                        ? excerptCandidate.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        : FeedParser.plainExcerptText(excerptCandidate.text)
                    if !clean.isEmpty {
                        let bounded = String(clean.prefix(2000))
                        if element == "description" || element == "summary" {
                            summaryExcerpt = bounded
                        } else {
                            contentExcerpt = bounded
                        }
                    }
                }
                element = ""
                capturesExcerpt = false
            } else {
                if suppressedExcerptDepth == current { suppressedExcerptDepth = nil }
                appendMarkupBoundary()
            }
            depth = current - 1
            return
        }
        element = ""
        depth = nil
        let cleanTitle = FeedParser.cleanTitle(FeedParser.plainText(title))
        guard !cleanTitle.isEmpty else { return }
        let url = link.flatMap { FeedParser.webLink($0, feed: source.url) }
        let id = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let publishedAt = FeedParser.date(published)
        let updatedAt = FeedParser.date(updated)
        let datedByUpdate = publishedAt == nil && updatedAt != nil && source.datesEntriesByUpdate
        let releasedAt = datedByUpdate ? updatedAt : publishedAt
        let chosenExcerpt: String
        if summaryExcerpt.isEmpty {
            chosenExcerpt = contentExcerpt
        } else if !contentExcerpt.isEmpty,
                  FeedParser.excerptRepeatsTitle(summaryExcerpt, title: cleanTitle),
                  contentExcerpt.count > summaryExcerpt.count {
            chosenExcerpt = contentExcerpt
        } else {
            chosenExcerpt = summaryExcerpt
        }
        let statusUpdatedAt = source.kind == .officialStatus && updatedAt == nil ? FeedParser.newestStatusUpdate(in: chosenExcerpt) : nil
        let htmlLinks = skipExcerpt ? [] : FeedParser.extractReferencedURLs(fromHTML: rawLinkHTML.text, feed: source.url, itemLink: url)
        let xhtmlLinks = skipExcerpt ? [] : FeedParser.filterReferencedURLs(xhtmlHrefs, feed: source.url, itemLink: url)
        let mergedLinks = Array((htmlLinks + xhtmlLinks).uniqued().prefix(5))
        items.append(FeedItem(
            id: id.isEmpty ? (url?.absoluteString ?? cleanTitle) : id,
            title: cleanTitle,
            link: url,
            published: releasedAt,
            source: source.itemSource,
            sourceID: source.id, kind: source.kind,
            publisherPublishedAt: releasedAt,
            updatedAt: datedByUpdate ? nil : updatedAt ?? statusUpdatedAt,
            excerpt: chosenExcerpt.isEmpty ? nil : chosenExcerpt,
            excerptIsPlainText: true,
            categories: categories.isEmpty ? nil : categories,
            referencedURLs: mergedLinks.isEmpty ? nil : mergedLinks
        ))
    }
}

extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

struct FeedStreamScanner: Sendable {
    enum FeedKind: Sendable {
        case rss, atom
    }

    struct EarlyStop: Sendable, Equatable {
        var cutOffset: Int
        var closingBytes: Data
    }

    private struct SourceTracker: Sendable {
        var source: FeedSource
        var titles: Set<String> = []
        var updates: Set<String> = []
        var acceptedCount = 0
    }

    private enum State: Sendable {
        case text
        case afterLT
        case afterLTBang
        case afterLTBangDash
        case inComment(dashes: Int)
        case inCDATAStart(matched: Int)
        case inCDATA(brackets: Int)
        case inPI(sawQuestion: Bool, bytes: [UInt8])
        case inDecl(quote: UInt8)
        case inStartTag(name: [UInt8], nameDone: Bool, quote: UInt8, lastWasSlash: Bool)
        case inEndTag(name: [UInt8], nameDone: Bool)
    }

    private static let cdataPrefix: [UInt8] = Array("[CDATA[".utf8)

    private var trackers: [SourceTracker]
    private(set) var isAborted = false
    private(set) var earlyStop: EarlyStop?
    private var bytesScanned = 0
    private var headerSample: [UInt8] = []
    private var state: State = .text
    private var tagStartOffset = 0
    private var openTags: [String] = []
    private var kind: FeedKind?
    private var rootTagName = ""
    private var channelTagName = ""
    private var rootOpenTagBytes = Data()
    private var channelOpenTagBytes = Data()
    private var activeItemStart: Int?
    private var firstDate: Date?
    private var lastDate: Date?
    private var datedCount = 0
    private var sawAscending = false

    init(sources: [FeedSource]) {
        self.trackers = sources.map { SourceTracker(source: $0) }
        if sources.isEmpty { isAborted = true }
    }

    mutating func feed(_ data: Data, newRange: Range<Int>) {
        guard !isAborted, earlyStop == nil, !newRange.isEmpty else { return }
        data.withUnsafeBytes { raw in
            let count = raw.count
            let lower = max(0, newRange.lowerBound)
            let upper = min(count, newRange.upperBound)
            guard lower < upper else { return }
            var index = lower
            while index < upper, !isAborted, earlyStop == nil {
                let byte = raw[index]
                if bytesScanned < 2 {
                    headerSample.append(byte)
                    if headerSample.count == 2 {
                        let b0 = headerSample[0], b1 = headerSample[1]
                        if (b0 == 0xFE && b1 == 0xFF) || (b0 == 0xFF && b1 == 0xFE) || b0 == 0x00 || b1 == 0x00 {
                            isAborted = true
                            return
                        }
                    }
                }
                bytesScanned += 1
                step(byte: byte, offset: index, data: data)
                index += 1
            }
        }
    }

    private mutating func step(byte: UInt8, offset: Int, data: Data) {
        switch state {
        case .text:
            if byte == UInt8(ascii: "<") {
                tagStartOffset = offset
                state = .afterLT
            }
        case .afterLT:
            switch byte {
            case UInt8(ascii: "!"):
                state = .afterLTBang
            case UInt8(ascii: "?"):
                state = .inPI(sawQuestion: false, bytes: [])
            case UInt8(ascii: "/"):
                state = .inEndTag(name: [], nameDone: false)
            case 0x20, 0x09, 0x0A, 0x0D, 0x3C, 0x3E:
                isAborted = true
            default:
                state = .inStartTag(name: [byte], nameDone: false, quote: 0, lastWasSlash: false)
            }
        case .afterLTBang:
            if byte == UInt8(ascii: "-") {
                state = .afterLTBangDash
            } else if byte == UInt8(ascii: "[") {
                state = .inCDATAStart(matched: 1)
            } else {
                state = .inDecl(quote: 0)
            }
        case .afterLTBangDash:
            if byte == UInt8(ascii: "-") {
                state = .inComment(dashes: 0)
            } else {
                isAborted = true
            }
        case .inComment(let dashes):
            if byte == 0x2D {
                state = .inComment(dashes: min(dashes + 1, 2))
            } else if byte == 0x3E && dashes >= 2 {
                state = .text
            } else {
                state = .inComment(dashes: 0)
            }
        case .inCDATAStart(let matched):
            if byte == Self.cdataPrefix[matched] {
                if matched + 1 == Self.cdataPrefix.count {
                    state = .inCDATA(brackets: 0)
                } else {
                    state = .inCDATAStart(matched: matched + 1)
                }
            } else {
                isAborted = true
            }
        case .inCDATA(let brackets):
            if byte == UInt8(ascii: "]") {
                state = .inCDATA(brackets: min(brackets + 1, 2))
            } else if byte == 0x3E && brackets >= 2 {
                state = .text
            } else {
                state = .inCDATA(brackets: 0)
            }
        case .inPI(let sawQuestion, var bytes):
            if sawQuestion && byte == 0x3E {
                validateXMLDeclaration(bytes)
                state = .text
            } else {
                if bytes.count < 256 { bytes.append(byte) }
                state = .inPI(sawQuestion: byte == 0x3F, bytes: bytes)
            }
        case .inDecl(let quote):
            if quote != 0 {
                if byte == quote { state = .inDecl(quote: 0) }
            } else if byte == 0x22 || byte == 0x27 {
                state = .inDecl(quote: byte)
            } else if byte == UInt8(ascii: "[") {
                isAborted = true
            } else if byte == 0x3E {
                state = .text
            }
        case .inStartTag(var name, let nameDone, var quote, let lastWasSlash):
            if quote != 0 {
                if byte == quote { quote = 0 }
                state = .inStartTag(name: name, nameDone: nameDone, quote: quote, lastWasSlash: false)
            } else if byte == 0x22 || byte == 0x27 {
                state = .inStartTag(name: name, nameDone: true, quote: byte, lastWasSlash: false)
            } else if byte == 0x3E {
                state = .text
                let tagName = String(decoding: name, as: UTF8.self)
                handleStartTag(tagName, selfClosing: lastWasSlash, startOffset: tagStartOffset, endOffset: offset + 1, data: data)
            } else if byte == 0x2F {
                state = .inStartTag(name: name, nameDone: true, quote: 0, lastWasSlash: true)
            } else if Self.isXMLWhitespace(byte) {
                state = .inStartTag(name: name, nameDone: true, quote: 0, lastWasSlash: false)
            } else {
                if !nameDone && name.count < 128 { name.append(byte) }
                state = .inStartTag(name: name, nameDone: nameDone, quote: 0, lastWasSlash: false)
            }
        case .inEndTag(var name, let nameDone):
            if byte == 0x3E {
                state = .text
                let tagName = String(decoding: name, as: UTF8.self)
                handleEndTag(tagName, endOffset: offset + 1, data: data)
            } else if Self.isXMLWhitespace(byte) {
                state = .inEndTag(name: name, nameDone: true)
            } else {
                if !nameDone && name.count < 128 { name.append(byte) }
                state = .inEndTag(name: name, nameDone: nameDone)
            }
        }
    }

    private mutating func validateXMLDeclaration(_ bytes: [UInt8]) {
        guard bytes.count >= 4 else { return }
        let text = String(decoding: bytes, as: UTF8.self)
        let lower = text.lowercased()
        guard lower.hasPrefix("xml"),
              let next = lower.dropFirst(3).first,
              next.isWhitespace else { return }
        guard let range = lower.range(of: #"encoding\s*=\s*["']([^"']+)["']"#, options: .regularExpression) else { return }
        let matched = String(lower[range])
        guard let eq = matched.firstIndex(of: "=") else { return }
        let encoding = matched[matched.index(after: eq)...]
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        if !["utf-8", "utf8", "us-ascii", "ascii"].contains(encoding) {
            isAborted = true
        }
    }

    private mutating func handleStartTag(_ tagName: String, selfClosing: Bool, startOffset: Int, endOffset: Int, data: Data) {
        guard !tagName.isEmpty else { isAborted = true; return }
        if selfClosing {
            if openTags.isEmpty { isAborted = true }
            return
        }
        let local = Self.localName(of: tagName)
        if openTags.isEmpty {
            if local == "rss" {
                kind = .rss
                rootTagName = tagName
                rootOpenTagBytes = data.subdata(in: startOffset..<endOffset)
            } else if local == "feed" {
                kind = .atom
                rootTagName = tagName
                rootOpenTagBytes = data.subdata(in: startOffset..<endOffset)
            } else {
                isAborted = true
                return
            }
        } else if kind == .rss {
            if openTags.count == 1 && local == "channel" {
                channelTagName = tagName
                channelOpenTagBytes = data.subdata(in: startOffset..<endOffset)
            } else if openTags.count == 2 && Self.localName(of: openTags[1]) == "channel" && local == "item" {
                activeItemStart = startOffset
            }
        } else if kind == .atom {
            if openTags.count == 1 && local == "entry" {
                activeItemStart = startOffset
            }
        }
        openTags.append(tagName)
    }

    private mutating func handleEndTag(_ tagName: String, endOffset: Int, data: Data) {
        guard let expected = openTags.popLast(), expected == tagName else {
            isAborted = true
            return
        }
        if kind == .rss && openTags.count == 2, let itemStart = activeItemStart {
            activeItemStart = nil
            evaluateItem(data.subdata(in: itemStart..<endOffset), endOffset: endOffset)
        } else if kind == .atom && openTags.count == 1, let itemStart = activeItemStart {
            activeItemStart = nil
            evaluateItem(data.subdata(in: itemStart..<endOffset), endOffset: endOffset)
        }
    }

    private mutating func evaluateItem(_ itemBytes: Data, endOffset: Int) {
        guard let kind, !trackers.isEmpty else { return }
        var wrapped = Data()
        wrapped.append(rootOpenTagBytes)
        if kind == .rss { wrapped.append(channelOpenTagBytes) }
        wrapped.append(itemBytes)
        let closing = kind == .rss ? "</\(channelTagName)></\(rootTagName)>" : "</\(rootTagName)>"
        wrapped.append(contentsOf: closing.utf8)

        let firstParsed = FeedParser.parseSingleItem(wrapped, source: trackers[0].source)
        guard firstParsed.isValid else {
            isAborted = true
            return
        }
        if let item = firstParsed.item, let date = item.publisherPublishedAt ?? item.updatedAt ?? item.published {
            if let prev = lastDate, date > prev {
                sawAscending = true
                isAborted = true
                return
            }
            if firstDate == nil { firstDate = date }
            lastDate = date
            datedCount += 1
        }

        for index in trackers.indices {
            let source = trackers[index].source
            let rawItem: FeedItem?
            if index == 0 {
                rawItem = firstParsed.item
            } else {
                let parsed = FeedParser.parseSingleItem(wrapped, source: source)
                guard parsed.isValid else { isAborted = true; return }
                rawItem = parsed.item
            }
            guard let rawItem else { continue }
            let item = source.isCommitLog ? FeedParser.withWholeWords(rawItem) : rawItem
            if source.skipsPrereleases && FeedParser.isPrerelease(item.title) { continue }
            if !source.matchesCategory(item) { continue }
            if let needle = source.linkContains, item.link?.absoluteString.contains(needle) != true { continue }
            if source.skipsTitlePrefixes.contains(where: { item.title.lowercased().hasPrefix($0.lowercased()) }) { continue }
            if source.suppressesRepeatedTitles && !trackers[index].titles.insert(item.title.lowercased()).inserted { continue }
            if source.isCommitLog, let key = FeedParser.dailyUpdateKey(item), !trackers[index].updates.insert(key).inserted { continue }
            trackers[index].acceptedCount += 1
        }

        if !sawAscending,
           datedCount >= 2,
           let firstDate, let lastDate, firstDate > lastDate,
           trackers.allSatisfy({ $0.acceptedCount >= FeedParser.itemLimit }) {
            earlyStop = EarlyStop(cutOffset: endOffset, closingBytes: Data(closing.utf8))
        }
    }

    private static func isXMLWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func localName(of tag: String) -> String {
        String(tag.split(separator: ":").last ?? Substring(tag))
    }
}
