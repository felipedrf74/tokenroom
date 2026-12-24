import Foundation
import CoreFoundation

enum SkillSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case trending, downloads, newest, development
    static let rankings: [SkillSort] = [.trending, .downloads, .newest]
    var id: String { rawValue }
    var apiValue: String {
        switch self { case .newest: "createdAt"; case .development: "downloads"; case .trending, .downloads: rawValue }
    }
    var category: String? { self == .development ? "development" : nil }
    var limit: Int {
        switch self { case .trending, .downloads, .newest: 30; case .development: 100 }
    }
    var label: String {
        switch self { case .trending: "Trending"; case .downloads: "Most downloaded"; case .newest: "Newest"; case .development: "Development" }
    }
    var explanation: String {
        switch self {
        case .trending: "ClawHub's trending ranking of its own uploads, from recent activity. Installs shown below are lifetime totals."
        case .downloads: "ClawHub's lifetime download ranking. Downloads do not establish compatibility."
        case .newest: "Recently published skills in ClawHub's catalog."
        case .development: "The most downloaded skills in ClawHub's development category."
        }
    }
}

enum SkillShelf: Hashable, Identifiable, Sendable {
    case curated
    case ranking(SkillSort)

    static let all: [SkillShelf] = [.curated] + SkillSort.rankings.map(SkillShelf.ranking)
    var id: String { label }
    var label: String {
        switch self { case .curated: "Picks"; case .ranking(let sort): sort.label }
    }
    var explanation: String {
        switch self {
        case .curated: "Picked on this device from ClawHub's most downloaded and development lists, by real use, by fit with software work and your tools, without near-duplicates."
        case .ranking(let sort): sort.explanation
        }
    }
}

struct SkillListing: Codable, Equatable, Sendable, Identifiable {
    var owner: String
    var slug: String
    var name: String
    var summary: String?
    var version: String?
    var updatedAt: Date?
    var downloads: Int?
    var stars: Int?
    var requirements: [String]
    var sourceRank: Int? = nil
    var installs: Int? = nil
    var versionCount: Int? = nil
    var createdAt: Date? = nil
    var categories: [String]? = nil
    var topics: [String]? = nil
    var recentDownloads: Int? = nil
    var recentInstalls: Int? = nil
    var isOfficial: Bool? = nil
    var isInstallable: Bool? = nil
    var id: String { owner + "/" + slug }
    var canonicalURL: URL { URL(string: "https://clawhub.ai/\(owner)/skills/\(slug)")! }
    var rankText: String { sourceRank.map { "Rank \($0)" } ?? "Rank not supplied" }
}
struct SkillPage: Sendable { var listings: [SkillListing]; var cursor: String? }
enum SkillFeed {
    static let sizeLimit = 2 * 1024 * 1024
    static let shelfLimit = 30
    static let communityNote = "Community uploads. ClawHub doesn't review them, so read a skill before you install it."

    struct Validator: Codable, Equatable, Sendable {
        var etag: String?
        var lastModified: String?
    }

    static func request(sort: SkillSort, validator: Validator? = nil) -> URLRequest {
        var components: URLComponents
        if sort == .trending {
            components = URLComponents(string: "https://clawhub.ai/api/v1/trending")!
            components.queryItems = [.init(name: "kind", value: "skills"), .init(name: "limit", value: String(sort.limit)), .init(name: "nonSuspiciousOnly", value: "true")]
        } else {
            components = URLComponents(string: "https://clawhub.ai/api/v1/skills")!
            components.queryItems = [.init(name: "sort", value: sort.apiValue), .init(name: "limit", value: String(sort.limit)), .init(name: "nonSuspiciousOnly", value: "true")]
            if let category = sort.category { components.queryItems?.append(.init(name: "category", value: category)) }
        }
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = TokenroomHTTP.timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag = validator?.etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified = validator?.lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        return request
    }

    static func parse(_ data: Data, limit: Int = shelfLimit) throws -> SkillPage {
        guard data.count <= sizeLimit, let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let items = root["items"] as? [[String: Any]] else { throw ProviderError.parse }
        var ids = Set<String>()
        let listings = items.prefix(limit).enumerated().compactMap { position, item -> SkillListing? in
            if item["ownerHandle"] == nil, item["publisher"] != nil || item["sourceIdentity"] != nil || item["rank"] != nil {
                return trending(item, position: position, ids: &ids)
            }
            guard let owner = segment(item["ownerHandle"]), let slug = segment(item["slug"]),
                  let name = item["displayName"] as? String, !name.isEmpty, ids.insert(owner + "/" + slug).inserted else { return nil }
            let stats = item["stats"] as? [String: Any]
            let version = item["latestVersion"] as? [String: Any]
            let metadata = item["metadata"] as? [String: Any]
            let openclaw = metadata?["openclaw"] as? [String: Any]
            let requires = (metadata?["requires"] ?? openclaw?["requires"]) as? [String: Any]
            let runtime = ["bins", "anyBins", "env", "config"].flatMap { key in
                (requires?[key] as? [String] ?? []).map { "\(key): \($0)" }
            }
            let platforms = ["os", "systems"].flatMap { key in
                (metadata?[key] as? [String] ?? []).map { "\(key): \($0)" }
            }
            return SkillListing(owner: owner, slug: slug, name: String(name.prefix(500)), summary: (item["summary"] as? String).map { String($0.prefix(2000)) }, version: version?["version"] as? String,
                                updatedAt: date(item["updatedAt"]), downloads: count(stats?["downloads"]), stars: count(stats?["stars"]), requirements: Array((runtime + platforms).prefix(100)), sourceRank: position + 1,
                                installs: count(stats?["installs"]), versionCount: count(stats?["versions"]), createdAt: date(item["createdAt"]),
                                categories: words(item["categories"]), topics: words(item["topics"]), isOfficial: flag(item["official"], (item["publisher"] as? [String: Any])?["official"]))
        }
        guard items.isEmpty || !listings.isEmpty else { throw ProviderError.parse }
        return SkillPage(listings: listings, cursor: root["nextCursor"] as? String)
    }

    private static func trending(_ item: [String: Any], position: Int, ids: inout Set<String>) -> SkillListing? {
        guard item["source"] as? String == "clawhub",
              (item["trust"] as? [String: Any])?["clawHubVerdict"] as? String == "clean" else { return nil }
        let publisher = item["publisher"] as? [String: Any]
        let identity = item["sourceIdentity"] as? [String: Any]
        guard let owner = segment(publisher?["handle"]) ?? segment(identity?["owner"]), let slug = segment(item["slug"]),
              let name = item["displayName"] as? String, !name.isEmpty, ids.insert(owner + "/" + slug).inserted else { return nil }
        let metrics = item["metrics"] as? [String: Any]
        let rank = count(item["rank"]).flatMap { $0 > 0 ? $0 : nil } ?? position + 1
        return SkillListing(owner: owner, slug: slug, name: String(name.prefix(500)), summary: (item["summary"] as? String).map { String($0.prefix(2000)) },
                            version: nil, updatedAt: nil, downloads: nil, stars: nil, requirements: [],
                            sourceRank: rank, installs: count(metrics?["lifetimeInstalls"]), categories: words(item["categories"]), topics: words(item["topics"]),
                            recentDownloads: count(metrics?["trending24hDownloads"]), recentInstalls: count(metrics?["trending24hInstalls"]),
                            isOfficial: flag(item["official"], publisher?["official"]),
                            isInstallable: ((item["trust"] as? [String: Any])?["installability"] as? String).map { $0 == "installable" })
    }
    private static func segment(_ raw: Any?) -> String? {
        guard let text = raw as? String, text.count <= 100,
              text.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil else { return nil }
        return text
    }
    private static func words(_ raw: Any?) -> [String]? {
        (raw as? [Any])?.prefix(20).compactMap { ($0 as? String).map { String($0.prefix(100)) } }
    }
    private static func flag(_ values: Any?...) -> Bool? {
        let known = values.compactMap { $0 as? Bool }
        return known.isEmpty ? nil : known.contains(true)
    }
    private static func number(_ raw: Any?) -> Double? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }
    private static func count(_ raw: Any?) -> Int? {
        guard let n = number(raw), n >= 0, n < Double(Int.max), n.rounded(.towardZero) == n else { return nil }
        return Int(n)
    }
    private static func date(_ raw: Any?) -> Date? {
        guard let n = number(raw), n >= 0, n <= 253_402_300_799_000 else { return nil }
        return Date(timeIntervalSince1970: n / 1000)
    }
}
