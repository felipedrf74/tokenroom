import Foundation
import Synchronization

enum PublicUsageName {
    static func known(_ raw: String?, kind: UsageParts.Kind) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespaces) else { return nil }
        return switch kind {
        case .models: models[name.lowercased()] ?? (isModel(name) || isSaved(name) ? name : nil)
        case .surfaces: surfaces[name.lowercased()]
        case .tools: tools[name.lowercased()]
        case .periods: UsagePartsSummary.Period(rawValue: name)?.rawValue
        case .balance: balances.contains(name) ? name : nil
        }
    }

    static let granted = "Granted"
    static let paid = "Paid"
    private static let balances: Set<String> = [granted, paid]
    private static let models = ["auto": "Auto", "code review": "Code review", "coding agent": "Coding agent", "raptor mini": "Raptor mini"]
    private static let surfaces = ["claude_code": "Claude Code", "claude code": "Claude Code", "claude apps": "Claude apps",
                                   "web, desktop & mobile": "Web, desktop & mobile"]
    private static let tools = ["search-prime": "Web search", "web search": "Web search", "web-reader": "Web reader", "web reader": "Web reader"]

    private static let vendors: Set<String> = ["openai", "anthropic", "google", "xai", "deepseek", "mistralai", "moonshotai", "zai", "meta", "minimax", "qwen"]
    private static let families: Set<String> = [
        "claude", "gpt", "chatgpt", "codex", "gemini", "gemma", "grok", "llama", "mistral", "ministral", "magistral", "codestral", "devstral",
        "kimi", "deepseek", "glm", "qwen", "minimax",
    ]
    private static let claudeTiers: Set<String> = ["opus", "sonnet", "haiku", "fable", "mythos"]
    private static let variants: Set<String> = [
        "mini", "nano", "lite", "small", "medium", "large", "air", "flash", "fast", "turbo", "instant", "plus", "pro", "max", "ultra", "heavy", "next",
        "thinking", "reasoning", "reasoner", "deep", "research", "high", "low", "xhigh", "coder", "coding", "code", "codex", "cyber", "spark", "scout", "maverick",
        "chat", "instruct", "vision", "image", "audio", "realtime", "distill", "preview", "latest", "experimental", "exp", "beta", "extended",
        "sol", "astra", "helium", "titanium", "neon", "carbon", "hydrogen", "mode", "oss", "vl", "search", "context", "non",
    ]
    private static let alsoPersonalNames: Set<String> = ["claude", "gemma", "max", "scout", "maverick", "sol", "astra"]
    private static let mostNumbers = 4
    private static let separators: Set<Character> = [" ", "-", ":", "/", "(", ")", ","]
    private static let number = "^(" + [
        #"[0-9]{1,2}(\.[0-9]{1,2}){0,2}[ovn]?"#,
        #"[vkmro][0-9](\.[0-9]{1,2})?"#,
        #"[0-9]{1,3}(\.[0-9])?[bmk]"#, #"[0-9]{1,2}x[0-9]{1,3}b"#, #"[ae][0-9]{1,3}b"#,
        #"202[3-9]((0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01]))?"#,
        #"(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])"#, #"2[3-9](0[1-9]|1[0-2])"#,
    ].joined(separator: "|") + ")$"

    private static func isModel(_ name: String) -> Bool {
        guard name.count <= 40, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || separators.contains($0)) }) else { return false }
        var words = words(in: name)
        if words.first == "auto" { words.removeFirst() }
        if words.starts(with: ["x", "ai"]) || words.starts(with: ["z", "ai"]) { words = words.dropFirst(2) }
        else if words.count > 1, vendors.contains(words[words.startIndex]), startsAModel(words[words.startIndex + 1]) { words.removeFirst() }
        guard let first = words.first, startsAModel(first) else { return false }
        let numbers = words.count(where: hasNumber)
        guard numbers <= mostNumbers, words.allSatisfy({ startsAModel($0) || variants.contains($0) || isNumber($0) }) else { return false }
        return numbers > 0 || !claudeTiers.isDisjoint(with: words) || alsoPersonalNames.isDisjoint(with: words)
    }

    private static func words(in name: String) -> ArraySlice<String> {
        name.lowercased().split(whereSeparator: separators.contains).map(String.init)[...]
    }

    private struct SavedModels {
        var read: (@Sendable () -> [String])?
        var names: Set<[String]> = []
        var readAt: ContinuousClock.Instant?
    }

    private static let saved = Mutex(SavedModels())
    private static let savedListLasts = Duration.seconds(3600)

    static func useSavedModels(_ read: (@Sendable () -> [String])?) {
        saved.withLock { $0 = SavedModels(read: read) }
    }

    static func savedModels(in directory: URL?) -> [String] {
        struct News: Decodable {
            struct Model: Decodable { var id: String, name: String }
            var models: [Model]
        }
        guard let url = directory?.appendingPathComponent(NewsCache.fileName), let data = try? Data(contentsOf: url),
              let news = try? JSONDecoder().decode(News.self, from: data) else { return [] }
        var names: [String] = []
        for model in news.models {
            names.append(model.id)
            names.append(model.name)
            let id = model.id.split(separator: "/", maxSplits: 1)
            if id.count == 2 { names.append(String(id[1])) }
            let title = model.name.split(separator: ":", maxSplits: 1)
            if title.count == 2 { names.append(String(title[1])) }
        }
        return names
    }

    private static func isSaved(_ name: String) -> Bool {
        guard name != UsageParts.other, name.count <= 60 else { return false }
        var words = words(in: name)
        if words.first == "auto" { words.removeFirst() }
        let known = saved.withLock { saved in
            guard let read = saved.read else { return Set<[String]>() }
            if saved.readAt.map({ $0.duration(to: .now) > savedListLasts }) ?? true {
                saved.names = Set(read().map { Array(Self.words(in: $0)) }.filter { $0.count > 1 || $0.contains(where: hasNumber) })
                saved.readAt = .now
            }
            return saved.names
        }
        return words.indices.contains { end in
            known.contains(Array(words[...end])) && words[(end + 1)...].allSatisfy { variants.contains($0) && !alsoPersonalNames.contains($0) }
        }
    }

    private static func startsAModel(_ word: String) -> Bool {
        families.contains(word) || claudeTiers.contains(word) || isNumberedFamily(word)
    }

    private static func isNumberedFamily(_ word: String) -> Bool {
        word.first == "o" && isNumber(word) || families.contains { word.hasPrefix($0) && isNumber(String(word.dropFirst($0.count))) }
    }

    private static func hasNumber(_ word: String) -> Bool { isNumber(word) || isNumberedFamily(word) }

    private static func isNumber(_ word: String) -> Bool { word.range(of: number, options: .regularExpression) != nil }
}
