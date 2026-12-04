import Foundation

enum Provider: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case grok
    case grokBot
    case claude
    case openai
    case cursor
    case copilot
    case antigravity
    case devin
    case zai
    case kimiCode
    case minimax
    case opencodeGo
    case openrouter
    case deepseek
    case moonshot
    case vercelGateway
    case openaiOrg
    case anthropicOrg
    case xaiOrg

    var id: String { rawValue }

    static let legacy: Set<Provider> = [.grok, .grokBot, .claude, .openai, .cursor]
}

struct ProviderDescriptor: Sendable {
    enum Category: String, Sendable {
        case subscription
        case apiBalance
        case orgSpend
    }

    enum Access: Sendable {
        case localLogin
        case codingPlanKey
        case pastedKey
    }

    var displayName: String
    var shortName: String
    var letter: String
    var monogram: String
    var tintHex: String
    var category: Category = .subscription
    var enabledByDefault: Bool = false
    var assetName: String?
    var iconIsMark = false
    var markPadding: Double = 0.18
    var menuGlyphName: String?
    var menuGlyphPadding: Double = 0.06
    var signInHint: String
    var expiredHint: String
    var minimumInterval: TimeInterval = 0
    var key: KeySpec? = nil
    var fallbackKey: KeySpec? = nil

    var access: Access {
        guard let key else { return .localLogin }
        return key.isCodingPlan ? .codingPlanKey : .pastedKey
    }

    var isUnofficial: Bool {
        access == .localLogin
    }
}

struct KeySpec: Sendable {
    var label = "API key"

    var createTitle: String {
        let article = label.first.map { "aeiouAEIOU".contains($0) } == true ? "an" : "a"
        return "Create \(article) \(label)"
    }
    var createURL: URL
    var prefixHint = ""
    var regions: [String] = []
    var choiceLabel = "Account"
    var note: String? = nil
    var isAdmin = false
    var isCodingPlan = false

    func wrongKindMessage(for key: String) -> String? {
        guard isAdmin, !prefixHint.isEmpty, !key.hasPrefix(prefixHint) else { return nil }
        let kind = prefixHint == "sk-admin-" && key.hasPrefix("sk-proj-") ? "a project key" : "not an \(label)"
        return "This is \(kind). Spend can only be read with an \(label), which starts with \(prefixHint). Use \(createTitle) above to make one."
    }
}

extension Provider {
    var descriptor: ProviderDescriptor {
        switch self {
        case .grok:
            ProviderDescriptor(
                displayName: "Grok Build",
                shortName: "Build",
                letter: "G",
                monogram: "G",
                tintHex: "#8E8E93",
                enabledByDefault: true,
                assetName: "ProviderBuild",
                menuGlyphName: "GlyphBuild",
                signInHint: "Sign in with grok login to see usage.",
                expiredHint: "Session expired. Sign in with grok login again."
            )
        case .grokBot:
            ProviderDescriptor(
                displayName: "Grok Bot",
                shortName: "Bot",
                letter: "B",
                monogram: "GB",
                tintHex: "#5E5CE6",
                enabledByDefault: true,
                assetName: "ProviderBot",
                menuGlyphName: "GlyphBot",
                signInHint: "Sign in to Grok Bot to see usage.",
                expiredHint: "Session expired. Sign in to Grok Bot again."
            )
        case .claude:
            ProviderDescriptor(
                displayName: "Claude",
                shortName: "Claude",
                letter: "C",
                monogram: "C",
                tintHex: "#D97757",
                enabledByDefault: true,
                assetName: "ProviderClaude",
                signInHint: "Sign in with claude login to see usage.",
                expiredHint: "Session expired. Sign in with claude login again.",
                minimumInterval: 5 * 60
            )
        case .openai:
            ProviderDescriptor(
                displayName: "OpenAI",
                shortName: "GPT",
                letter: "O",
                monogram: "O",
                tintHex: "#10A37F",
                enabledByDefault: true,
                assetName: "ProviderGPT",
                menuGlyphName: "GlyphGPT",
                signInHint: "Sign in with codex login to see usage.",
                expiredHint: "Session expired. Sign in with codex login again."
            )
        case .cursor:
            ProviderDescriptor(
                displayName: "Cursor",
                shortName: "Cursor",
                letter: "U",
                monogram: "Cu",
                tintHex: "#636366",
                enabledByDefault: true,
                assetName: "ProviderCursor",
                menuGlyphName: "GlyphCursor",
                signInHint: "Sign in to Cursor to see usage.",
                expiredHint: "Session expired. Sign in to Cursor again."
            )
        case .copilot:
            ProviderDescriptor(
                displayName: "GitHub Copilot",
                shortName: "Copilot",
                letter: "H",
                monogram: "GH",
                tintHex: "#24292F",
                assetName: "ProviderCopilot",
                iconIsMark: true,
                menuGlyphName: "ProviderCopilot",
                signInHint: "Sign in with gh auth login, or in a Copilot editor extension, to see usage.",
                expiredHint: "GitHub session expired. Run gh auth login again.",
                minimumInterval: 5 * 60,
                fallbackKey: KeySpec(
                    label: "fine-grained token",
                    createURL: URL(string: "https://github.com/settings/personal-access-tokens/new")!,
                    prefixHint: "github_pat_",
                    regions: CopilotBilling.plans.map(\.name),
                    choiceLabel: "Plan",
                    note: "Give the token the Plan (read) account permission. Only Copilot you pay for yourself shows up; GitHub doesn't report the plan, so pick it here."
                )
            )
        case .antigravity:
            ProviderDescriptor(
                displayName: "Antigravity",
                shortName: "Antigravity",
                letter: "A",
                monogram: "AG",
                tintHex: "#4285F4",
                assetName: "ProviderAntigravity",
                iconIsMark: true,
                markPadding: 0.07,
                menuGlyphName: "GlyphAntigravity",
                signInHint: "Sign in to Antigravity, and install agy 1.1.11 or later, to see usage.",
                expiredHint: "Session expired. Open Antigravity to sign in again.",
                minimumInterval: 5 * 60
            )
        case .devin:
            ProviderDescriptor(
                displayName: "Devin",
                shortName: "Devin",
                letter: "D",
                monogram: "DV",
                tintHex: "#2F6F5E",
                assetName: "ProviderDevin",
                menuGlyphName: "GlyphDevin",
                signInHint: "Sign in to Devin Desktop to see usage.",
                expiredHint: "Session expired. Sign in to Devin Desktop again."
            )
        case .zai:
            ProviderDescriptor(
                displayName: "Z.ai",
                shortName: "Z.ai",
                letter: "Z",
                monogram: "Z",
                tintHex: "#2D5BFF",
                assetName: "ProviderZai",
                menuGlyphName: "GlyphZai",
                signInHint: "Add a Z.ai API key, or use a GLM Coding Plan key in Claude Code on this Mac.",
                expiredHint: "Z.ai rejected this key. It may belong to the other region.",
                minimumInterval: 5 * 60,
                key: KeySpec(createURL: URL(string: "https://z.ai/manage-apikey/apikey-list")!, regions: ["Global", "China"], isCodingPlan: true)
            )
        case .kimiCode:
            ProviderDescriptor(
                displayName: "Kimi Code",
                shortName: "Kimi",
                letter: "K",
                monogram: "K",
                tintHex: "#1F2937",
                assetName: "ProviderKimi",
                iconIsMark: true,
                menuGlyphName: "ProviderKimi",
                signInHint: "Sign in with the kimi CLI (Kimi Code), or add a Kimi Code API key.",
                expiredHint: "Session expired. Run kimi once to refresh it, or add an API key.",
                minimumInterval: 5 * 60,
                key: KeySpec(createURL: URL(string: "https://www.kimi.com/code/console")!, prefixHint: "sk-kimi-", regions: ["Global", "China"], isCodingPlan: true)
            )
        case .minimax:
            ProviderDescriptor(
                displayName: "MiniMax",
                shortName: "MiniMax",
                letter: "M",
                monogram: "MM",
                tintHex: "#E2167E",
                assetName: "ProviderMiniMax",
                iconIsMark: true,
                menuGlyphName: "ProviderMiniMax",
                signInHint: "Add a MiniMax Coding Plan key, or use one in Claude Code on this Mac.",
                expiredHint: "MiniMax rejected this key. It may belong to the other region.",
                minimumInterval: 5 * 60,
                key: KeySpec(createURL: URL(string: "https://platform.minimax.io/user-center/basic-information/interface-key")!, regions: ["Global", "China"], isCodingPlan: true)
            )
        case .opencodeGo:
            ProviderDescriptor(
                displayName: "OpenCode Go",
                shortName: "OpenCode",
                letter: "O",
                monogram: "OC",
                tintHex: "#211E1E",
                assetName: "ProviderOpenCode",
                iconIsMark: true,
                menuGlyphName: "GlyphOpenCode",
                signInHint: "Sign in to OpenCode Go in OpenCode, or add its API key.",
                expiredHint: "OpenCode rejected this key. Sign in to OpenCode again.",
                minimumInterval: 5 * 60,
                key: KeySpec(createURL: URL(string: "https://opencode.ai/go")!, isCodingPlan: true)
            )
        case .openrouter:
            ProviderDescriptor(
                displayName: "OpenRouter",
                shortName: "OpenRouter",
                letter: "R",
                monogram: "OR",
                tintHex: "#6467F2",
                category: .apiBalance,
                assetName: "ProviderOpenRouter",
                iconIsMark: true,
                menuGlyphName: "ProviderOpenRouter",
                signInHint: "Add an OpenRouter API key to see usage.",
                expiredHint: "Couldn't use this OpenRouter key. Add a new one in Settings.",
                key: KeySpec(createURL: URL(string: "https://openrouter.ai/settings/keys")!, prefixHint: "sk-or-")
            )
        case .deepseek:
            ProviderDescriptor(
                displayName: "DeepSeek",
                shortName: "DeepSeek",
                letter: "D",
                monogram: "DS",
                tintHex: "#4D6BFE",
                category: .apiBalance,
                assetName: "ProviderDeepSeek",
                iconIsMark: true,
                menuGlyphName: "ProviderDeepSeek",
                signInHint: "Add a DeepSeek API key to see your balance.",
                expiredHint: "Couldn't use this DeepSeek key. Add a new one in Settings.",
                minimumInterval: 5 * 60,
                key: KeySpec(createURL: URL(string: "https://platform.deepseek.com/api_keys")!, prefixHint: "sk-")
            )
        case .moonshot:
            ProviderDescriptor(
                displayName: "Moonshot",
                shortName: "Moonshot",
                letter: "M",
                monogram: "MS",
                tintHex: "#16191E",
                category: .apiBalance,
                assetName: "ProviderMoonshot",
                signInHint: "Add a Moonshot API key to see your balance.",
                expiredHint: "Couldn't use this Moonshot key. It may belong to the other region.",
                minimumInterval: 5 * 60,
                key: KeySpec(createURL: URL(string: "https://platform.kimi.ai/console/api-keys")!, prefixHint: "sk-", regions: ["Global", "China"])
            )
        case .vercelGateway:
            ProviderDescriptor(
                displayName: "Vercel AI Gateway",
                shortName: "Vercel",
                letter: "V",
                monogram: "V",
                tintHex: "#000000",
                category: .apiBalance,
                assetName: "ProviderVercel",
                iconIsMark: true,
                menuGlyphName: "ProviderVercel",
                menuGlyphPadding: 0.10,
                signInHint: "Add an AI Gateway API key to see your credits.",
                expiredHint: "Couldn't use this AI Gateway key. Add a new one in Settings.",
                minimumInterval: 5 * 60,
                key: KeySpec(createURL: URL(string: "https://vercel.com/dashboard/ai-gateway/api-keys")!)
            )
        case .openaiOrg:
            ProviderDescriptor(
                displayName: "OpenAI API",
                shortName: "OpenAI API",
                letter: "O",
                monogram: "OA",
                tintHex: "#0E7C66",
                category: .orgSpend,
                assetName: "ProviderGPT",
                signInHint: "Add an OpenAI Admin key to see this month's spend.",
                expiredHint: "Couldn't use this key. It needs to be an OpenAI Admin key.",
                minimumInterval: 15 * 60,
                key: KeySpec(label: "Admin key", createURL: URL(string: "https://platform.openai.com/settings/organization/admin-keys")!, prefixHint: "sk-admin-", isAdmin: true)
            )
        case .anthropicOrg:
            ProviderDescriptor(
                displayName: "Anthropic API",
                shortName: "Anthropic",
                letter: "A",
                monogram: "AN",
                tintHex: "#B85C38",
                category: .orgSpend,
                assetName: "ProviderAnthropic",
                iconIsMark: true,
                menuGlyphName: "ProviderAnthropic",
                signInHint: "Add an Anthropic Admin key to see this month's spend.",
                expiredHint: "Couldn't use this key. It needs to be an Anthropic Admin key.",
                minimumInterval: 15 * 60,
                key: KeySpec(label: "Admin key", createURL: URL(string: "https://console.anthropic.com/settings/admin-keys")!, prefixHint: "sk-ant-admin", isAdmin: true)
            )
        case .xaiOrg:
            ProviderDescriptor(
                displayName: "xAI API",
                shortName: "xAI API",
                letter: "X",
                monogram: "XA",
                tintHex: "#3A3A3C",
                category: .orgSpend,
                signInHint: "Add an xAI management key to see spend and credits.",
                expiredHint: "Couldn't use this key. It needs to be an xAI management key.",
                minimumInterval: 15 * 60,
                key: KeySpec(label: "Management key", createURL: URL(string: "https://console.x.ai")!, isAdmin: true)
            )
        }
    }

    var displayName: String { descriptor.displayName }
    var key: KeySpec? { descriptor.key }
    var usesAPIKey: Bool { descriptor.key != nil }
    var keySpec: KeySpec? { descriptor.key ?? descriptor.fallbackKey }
    var readsWithKey: Bool { keySpec != nil }
    var access: ProviderDescriptor.Access { descriptor.access }
    var shortName: String { descriptor.shortName }
    var letter: String { descriptor.letter }
    var monogram: String { descriptor.monogram }
    var tintHex: String { descriptor.tintHex }
    var category: ProviderDescriptor.Category { descriptor.category }
    var enabledByDefault: Bool { descriptor.enabledByDefault }
    var assetName: String? { descriptor.assetName }
    var iconIsMark: Bool { descriptor.iconIsMark }
    var markPadding: Double { descriptor.markPadding }
    var menuGlyphName: String? { descriptor.menuGlyphName }
    var menuGlyphPadding: Double { descriptor.menuGlyphPadding }
    var signInHint: String { descriptor.signInHint }
    var expiredHint: String { descriptor.expiredHint }
    var minimumInterval: TimeInterval { descriptor.minimumInterval }
    var isUnofficial: Bool { descriptor.isUnofficial }
}
