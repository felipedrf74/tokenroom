import Foundation

enum SkillCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case coding, agents, security, research, documents, apps, media, business, everyday, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .coding: "Coding"
        case .agents: "Agents and memory"
        case .security: "Security"
        case .research: "Search and web"
        case .documents: "Documents and data"
        case .apps: "Apps and services"
        case .media: "Media"
        case .business: "Business and finance"
        case .everyday: "Everyday"
        case .other: "Other"
        }
    }

    var readerFit: Double {
        switch self {
        case .coding: 1
        case .research, .security, .documents: 0.85
        case .agents, .apps: 0.7
        case .media: 0.5
        case .other: 0.3
        case .business, .everyday: 0
        }
    }

    private var declared: Set<String> {
        switch self {
        case .coding: ["development", "operations"]
        case .agents: ["agents"]
        case .security: ["security"]
        case .research: ["research"]
        case .documents: ["knowledge"]
        case .apps: ["integrations", "communication", "productivity", "automation"]
        case .media: ["creative"]
        case .business: ["finance"]
        case .everyday: ["lifestyle"]
        case .other: []
        }
    }

    private static let vocabulary = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.terms) })

    private var terms: Set<String> {
        switch self {
        case .coding:
            ["code", "coding", "git", "github", "gitlab", "debug", "debugging", "refactor", "refactoring", "test", "tests", "testing", "unit", "compiler",
             "programming", "frontend", "backend", "typescript", "javascript", "python", "swift", "rust", "react", "sql", "postgresql", "database", "docker",
             "kubernetes", "deploy", "ci", "lsp", "ide", "repository", "repositories", "commit", "commits", "playwright", "ui", "ux", "terminal", "devops",
             "pr", "prs", "changelog", "changelogs", "branch", "branches"]
        case .agents:
            ["agent", "agents", "memory", "subagent", "subagents", "orchestration", "orchestrate", "multi", "prompt", "prompts", "context", "session", "sessions",
             "skill", "skills", "learnings", "improvement", "improving", "planning", "ontology", "mcp"]
        case .security:
            ["security", "vulnerability", "vulnerabilities", "audit", "auditor", "auditing", "owasp", "secrets", "phishing", "injection", "malware", "firewall",
             "sandbox", "password", "passwords", "threat", "permissions"]
        case .research:
            ["search", "scrape", "scraping", "scraper", "crawl", "crawler", "browser", "web", "research", "arxiv", "rss", "news", "websites", "transcripts", "papers"]
        case .documents:
            ["pdf", "pdfs", "docx", "word", "excel", "xlsx", "csv", "spreadsheet", "spreadsheets", "document", "documents", "markdown", "text", "writing",
             "presentation", "slides", "ppt", "pptx", "speech", "transcribe", "transcription", "diagram", "diagrams", "data"]
        case .apps:
            ["gmail", "email", "emails", "calendar", "calendars", "drive", "slack", "notion", "trello", "jira", "linear", "obsidian", "notes", "reminders",
             "api", "workspace", "contacts", "discord", "telegram", "whatsapp", "n8n", "zapier", "webhook"]
        case .media:
            ["image", "images", "video", "videos", "audio", "music", "photo", "photos", "animation", "podcast", "voice", "narration", "ffmpeg"]
        case .business:
            ["marketing", "seo", "ads", "advertising", "sales", "ecommerce", "shopify", "amazon", "inventory", "stock", "stocks", "crypto", "trading", "invoice",
             "invoices", "tax", "finance", "finances", "budget", "portfolio", "campaign", "campaigns", "tiktok", "instagram", "seller", "customer", "customers"]
        case .everyday:
            ["weather", "recipe", "recipes", "fitness", "sleep", "health", "travel", "shopping", "speakers", "sonos", "apartment", "game", "games", "horoscope", "maps"]
        case .other: []
        }
    }

    private static let codingPhrases = ["pull request", "pull requests", "release notes", "release note"]

    static func of(_ listing: SkillListing) -> SkillCategory {
        of(listing, title: Set(SkillSelection.words(listing.name + " " + listing.slug)), summary: Set(SkillSelection.words(listing.summary ?? "")))
    }

    static func of(_ listing: SkillListing, title: Set<String>, summary: Set<String>) -> SkillCategory {
        let declared = Set((listing.categories ?? []).map { $0.lowercased() })
        let topics = Set((listing.topics ?? []).flatMap(SkillSelection.words))
        let titlePhrase = SkillSelection.words(listing.name + " " + listing.slug).joined(separator: " ")
        let summaryPhrase = SkillSelection.words(listing.summary ?? "").joined(separator: " ")
        let hasCodingTitlePhrase = codingPhrases.contains(where: titlePhrase.contains)
        let hasCodingSummaryPhrase = codingPhrases.contains(where: summaryPhrase.contains)
        var best = SkillCategory.other, most = 0
        for category in allCases {
            let terms = vocabulary[category] ?? []
            var points = 3 * min(2, title.intersection(terms).count)
            points += declared.isDisjoint(with: category.declared) ? 0 : 2
            points += min(3, summary.intersection(terms).count)
            points += min(2, topics.intersection(terms).count)
            if category == .coding {
                if hasCodingTitlePhrase { points += 6 }
                if hasCodingSummaryPhrase { points += 2 }
            }
            if points > most { best = category; most = points }
        }
        return best
    }
}
