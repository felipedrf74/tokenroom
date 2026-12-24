import XCTest
@testable import Tokenroom

final class NewsModelNamesTableTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private enum CaseKind {
        case launch(title: String, source: String)
        case fold(a: String, sourceA: String, b: String, sourceB: String, sameLink: Bool = false, linksOfficial: Bool = false)
        case covers(title: String, source: String, excerpt: String? = nil, vendor: String, model: String)
    }

    private struct TableCase {
        let group: String
        let kind: CaseKind
        let expected: Bool
    }

    private static let capturedOpenRouterModels: [(vendor: String, name: String)] = [
        ("openai", "OpenAI: GPT-6.2 Cyber"), ("anthropic", "Anthropic: Claude Opus 5.6"), ("anthropic", "Anthropic: Claude Sonnet 5.6"), ("subquadratic", "Subquadratic: SubQ Savant 1.5"),
        ("prime-intellect", "Prime Intellect: INTELLECT-4"), ("meta", "Meta: Muse Glimmer 1.5"), ("google", "Google: Gemini Helium"), ("mistralai", "Mistral: Mistral 5 Flash"),
        ("mistralai", "Mistral: Mistral 5 Nano"), ("nex-agi", "Nex AGI: Nex-IC"), ("google", "Google: Lyria 4"), ("juice", "MagicPath: Juice 1"),
        ("scaledown", "ScaleDown: Toolcall Fast"), ("deepseek", "DeepSeek: DeepSeek V4.1 Flash 1214"), ("openai", "OpenAI: GPT-6.3 Astra"), ("google", "Google: Nano Banana 3"),
        ("meta", "Meta: Muse Ember 1.1"), ("qwen", "Qwen: Qwen4 35B A3B"), ("minimax", "MiniMax: MiniMax M4"), ("recursive", "Recursive: Flint 1.1"),
        ("z-ai", "Z.ai: GLM 5.4"), ("amazon", "Amazon Ergo"), ("scaledown", "ScaleDown: Toolcall"), ("stepfun", "StepFun: Step 5"),
        ("inclusionai", "inclusionAI: LingSante 3.1 Air VL"), ("inclusionai", "inclusionAI: Ling 3.2 Air"), ("upstage", "Upstage: Solar Mini 4.5"), ("upstage", "Upstage: Solar Pro 4 Contributor"),
        ("xiaomi", "Xiaomi: MiMo-V2.6-Flash-MOPD"), ("thinkingmachines", "Thinking Machines: Inkling 2 Mini"), ("radixark", "RadixArk: DaisyRose 27B"), ("mistralai", "Mistral: Pixtral Large 2502"),
        ("google", "Google: Gemini 4 Neon"), ("openai", "OpenAI: GPT-6.2 Astra Pro"), ("openai", "OpenAI: GPT-6.2 Astra"), ("openai", "OpenAI: GPT-6.2 Sol Pro"),
        ("openai", "OpenAI: GPT-6.2 Sol"), ("tencent", "Tencent: Hy4 flash"), ("qwen", "Qwen: Qwen4 Max"), ("inclusionai", "inclusionAI: Ling 3.2 Flash"),
        ("google", "Google: Gemini 4 Hydrogen"), ("baidu", "Baidu: ERNIE-5.5-Flash-Preview"), ("baidu", "Baidu: ERNIE-Light-DT-1.0"), ("google", "Google: Gemini 4 Carbon"),
        ("thinkingmachines", "Thinking Machines: Inkling 2 Small"), ("anthropic", "Anthropic: Claude Fable 5.2"), ("meta", "Meta: Muse Ember"), ("anthropic", "Anthropic: Claude Mythos 5.2"),
        ("liquid", "LiquidAI: LFM3-1.7B"), ("google", "Google: Gemini Omni 1.2 Flash"), ("kt", "KT: Mi:dm K 3.0 Pro"), ("google", "Google: Gemini Omni 1.1 Flash"),
        ("ricursiveai", "Ricursive: Ripple 65B Preview"), ("tencent", "Tencent: Hy4"), ("motif-technologies", "Motif Technologies: Motif 3"), ("z-ai", "Z.ai: GLM 5.3 FlashX Legal"),
        ("openai", "OpenAI: GPT-5.6 Cyber"), ("anthropic", "Anthropic: Claude Mythos 5"), ("anthropic", "Anthropic: Claude Mythos 5.1"), ("particle-ai", "Particle AI: Particle-1"),
        ("openai", "OpenAI: GPT-6.1 Terra Pro"), ("openai", "OpenAI: GPT-6.1 Terra"), ("moonshotai", "MoonshotAI: Kimi K3.1 Pro"), ("minimax", "MiniMax: MiniMax M3.1 Flash"),
        ("deepseek", "DeepSeek: DeepSeek V4.1 Flash 1017"), ("elorian", "Elorian: Glimpse"), ("reflection", "Reflection: Beam 1.0 501B A23B"), ("prism-ml", "PrismML: Ternary Bonsai 2 9B"),
        ("meta", "Meta: Muse Spark Open"), ("nvidia", "NVIDIA: Nemotron 3.5 Super VL"), ("liquid", "LiquidAI: LFM2.5-24B-A2B"), ("google", "Google: Gemini 4 Argon"),
        ("scaledown", "ScaleDown: Summarize"), ("scaledown", "ScaleDown: Extract"), ("meta", "Meta: Muse Wonder"), ("anthropic", "Anthropic: Claude Haiku 5.5"),
        ("google", "Google: Nano Banana 2.1"), ("mistralai", "Mistral: Mistral Large 4"), ("inclusionai", "inclusionAI: Ling 3.1 Flash"), ("openai", "OpenAI: GPT-6.1 Sol Pro"),
        ("openai", "OpenAI: GPT-6.1 Sol"), ("anthropic", "Anthropic: Claude Sonnet 5.5"), ("typesafe", "TypeSafe: Jev Router"), ("perceptron", "Perceptron: Perceptron Mk1.5"),
        ("fireworks", "Fireworks: Ember-1"), ("z-ai", "Z.ai: GLM 5.3 Prime"), ("qwen", "Qwen: Qwen3.8 Max Prime"), ("aion-labs", "AionLabs: Aion 3.5 Mini"),
        ("aion-labs", "AionLabs: Aion 3.5"), ("cohere", "Cohere: Command A+"), ("openai", "OpenAI: GPT-6 Luna Pro"), ("openai", "OpenAI: GPT-6 Luna"),
        ("openai", "OpenAI: GPT-6 Sol Pro"), ("openai", "OpenAI: GPT-6 Sol"), ("anthropic", "Anthropic: Claude Opus 5.5"), ("nvidia", "NVIDIA: Switchyard"),
        ("xiaomi", "Xiaomi: MiMo-V2.6-Pro-UltraSpeed"), ("xiaomi", "Xiaomi: MiMo-V2.6-Flash"), ("xiaomi", "Xiaomi: MiMo-V2.6-Pro"), ("x-ai", "SpaceXSI: Grok 4.7"),
        ("qwen", "Qwen: Qwen3.8 Omni Flash"), ("prism-ml", "PrismML: Ternary Bonsai 2 27B"), ("z-ai", "Z.ai: GLM 5.3 FlashX"), ("inference-net", "Inference.net: Schematron V2 Turbo"),
        ("inference-net", "Inference.net: Schematron V2 Small"), ("sakana", "Sakana: Fugu Ultra v2"), ("sakana", "Sakana: Fugu Max"), ("deepseek", "DeepSeek: DeepSeek V4.1 Flash"),
        ("openai", "OpenAI: GPT-6 Astra"), ("openai", "OpenAI: GPT-6 Astra Pro"), ("qwen", "Qwen: Qwen3.8 Max (0902)"), ("meta", "Meta: Muse Spark 1.3"),
        ("google", "Google: Gemini 3.8 Flash"), ("anthropic", "Anthropic: Claude Fable 5.1"), ("ibm-granite", "IBM: Granite 4.2 8B"), ("qwen", "Qwen: Qwen3.8 Flash"),
        ("z-ai", "Z.ai: GLM 5.3 Flash"), ("deepseek", "DeepSeek: DeepSeek V4 Flash Vision Exp"), ("tencent", "Tencent: Hy-MT2-1.8B"), ("tencent", "Tencent: Hy-MT2-30B-A3B"),
        ("tencent", "Tencent: Hy-MT2-7B"), ("z-ai", "Z.ai: GLM 5.3"), ("qwen", "Qwen: Qwen3.8 27B"), ("google", "Google: Gemini 3.7 Flash"),
        ("bytedance-seed", "ByteDance Seed: Seed 2.1 Turbo"), ("qwen", "Qwen: Qwen3.8 2.4T A95B"), ("deepseek", "DeepSeek: DeepSeek V4 Pro 0813"), ("x-ai", "SpaceXSI: Grok 4.6"),
        ("nvidia", "NVIDIA: Nemotron 3.5 Lightning"), ("sakana", "Sakana: Sakana Namazu"), ("upstage", "Upstage: Solar Pro 4"), ("meta", "Meta: Muse Glimmer 30B"),
        ("meta", "Meta: Muse Spark 1.2"), ("deepseek", "DeepSeek: DeepSeek V4 Flash 0731"), ("thinkingmachines", "Thinking Machines: Inkling Small"), ("qwen", "Qwen: Qwen3.7 Flash"),
        ("anthropic", "Anthropic: Claude Opus 5"), ("google", "Google: Gemini 3.6 Flash"), ("google", "Google: Gemini 3.5 Flash Lite"), ("thinkingmachines", "Thinking Machines: Inkling"),
        ("moonshotai", "MoonshotAI: Kimi K3"), ("meta", "Meta: Muse Spark 1.1"), ("openai", "OpenAI: GPT-5.6 Luna Pro"), ("openai", "OpenAI: GPT-5.6 Luna"),
        ("openai", "OpenAI: GPT-5.6 Terra Pro"), ("openai", "OpenAI: GPT-5.6 Terra"), ("openai", "OpenAI: GPT-5.6 Sol Pro"), ("openai", "OpenAI: GPT-5.6 Sol"),
        ("x-ai", "SpaceXSI: Grok 4.5"), ("aion-labs", "AionLabs: Aion-3.0-Mini"), ("aion-labs", "AionLabs: Aion-3.0"), ("anthropic", "Anthropic: Claude Sonnet 5"),
        ("google", "Google: Nano Banana 2 Lite (Gemini 3.1 Flash Lite Image)"), ("sakana", "Sakana: Fugu Ultra"), ("google", "Google: Nano Banana 2 (Gemini 3.1 Flash Image)"), ("google", "Google: Nano Banana Pro (Gemini 3 Pro Image)"),
        ("z-ai", "Z.ai: GLM 5.2"), ("moonshotai", "MoonshotAI: Kimi K2.7 Code"), ("anthropic", "Anthropic: Claude Fable 5"), ("nvidia", "NVIDIA: Nemotron 3 Ultra"),
        ("qwen", "Qwen: Qwen3.7 Plus"), ("minimax", "MiniMax: MiniMax M3"), ("stepfun", "StepFun: Step 3.7 Flash"), ("anthropic", "Anthropic: Claude Opus 4.8"),
        ("qwen", "Qwen: Qwen3.7 Max"), ("google", "Google: Gemini 3.5 Flash"), ("perceptron", "Perceptron: Perceptron Mk1"), ("google", "Google: Gemini 3.1 Flash Lite"),
        ("x-ai", "SpaceXSI: Grok 4.3"), ("mistralai", "Mistral: Mistral Medium 3.5"), ("nvidia", "NVIDIA: Nemotron 3 Nano Omni"), ("qwen", "Qwen: Qwen3.5 Plus 2026-04-20"),
        ("qwen", "Qwen: Qwen3.6 Flash"), ("qwen", "Qwen: Qwen3.6 35B A3B"), ("qwen", "Qwen: Qwen3.6 27B"), ("openai", "OpenAI: GPT-5.5 Pro"),
        ("openai", "OpenAI: GPT-5.5"), ("deepseek", "DeepSeek: DeepSeek V4 Pro 0423"), ("deepseek", "DeepSeek: DeepSeek V4 Flash 0423"), ("openai", "OpenAI: GPT-5.4 Image 2"),
        ("moonshotai", "MoonshotAI: Kimi K2.6"), ("anthropic", "Anthropic: Claude Opus 4.7"), ("z-ai", "Z.ai: GLM 5.1"), ("google", "Google: Gemma 4 26B A4B"),
        ("google", "Google: Gemma 4 31B"), ("qwen", "Qwen: Qwen3.6 Plus"), ("z-ai", "Z.ai: GLM 5V Turbo"), ("x-ai", "SpaceXSI: Grok 4.20 Multi-Agent"),
        ("x-ai", "SpaceXSI: Grok 4.20"), ("google", "Google: Lyria 3 Pro Preview"), ("google", "Google: Lyria 3 Clip Preview"), ("rekaai", "Reka Edge"),
        ("minimax", "MiniMax: MiniMax M2.7"), ("openai", "OpenAI: GPT-5.4 Nano"), ("openai", "OpenAI: GPT-5.4 Mini"), ("mistralai", "Mistral: Mistral Small 4"),
        ("nvidia", "NVIDIA: Nemotron 3 Super"), ("bytedance-seed", "ByteDance Seed: Seed-2.0-Lite"), ("qwen", "Qwen: Qwen3.5-9B"), ("openai", "OpenAI: GPT-5.4 Pro"),
        ("openai", "OpenAI: GPT-5.4"), ("google", "Google: Gemini 3.1 Flash Lite Preview"), ("bytedance-seed", "ByteDance Seed: Seed-2.0-Mini"), ("google", "Google: Nano Banana 2 (Gemini 3.1 Flash Image Preview)"),
        ("qwen", "Qwen: Qwen3.5-35B-A3B"), ("qwen", "Qwen: Qwen3.5-27B"), ("qwen", "Qwen: Qwen3.5-122B-A10B"), ("qwen", "Qwen: Qwen3.5-Flash"),
        ("google", "Google: Gemini 3.1 Pro Preview Custom Tools"), ("openai", "OpenAI: GPT-5.3-Codex"), ("aion-labs", "AionLabs: Aion-2.0"), ("google", "Google: Gemini 3.1 Pro Preview"),
        ("anthropic", "Anthropic: Claude Sonnet 4.6"), ("qwen", "Qwen: Qwen3.5 Plus 2026-02-15"), ("qwen", "Qwen: Qwen3.5 397B A17B"), ("minimax", "MiniMax: MiniMax M2.5"),
        ("z-ai", "Z.ai: GLM 5"), ("anthropic", "Anthropic: Claude Opus 4.6"), ("qwen", "Qwen: Qwen3 Coder Next"), ("moonshotai", "MoonshotAI: Kimi K2.5"),
        ("writer", "Writer: Palmyra X5"), ("openai", "OpenAI: GPT Audio"), ("openai", "OpenAI: GPT Audio Mini"), ("z-ai", "Z.ai: GLM 4.7 Flash"),
        ("openai", "OpenAI: GPT-5.2-Codex"), ("z-ai", "Z.ai: GLM 4.7"), ("google", "Google: Gemini 3 Flash Preview"), ("openai", "OpenAI: GPT-5.2 Chat"),
        ("openai", "OpenAI: GPT-5.2 Pro"), ("openai", "OpenAI: GPT-5.2"), ("relace", "Relace: Relace Search"), ("z-ai", "Z.ai: GLM 4.6V"),
        ("openai", "OpenAI: GPT-5.1-Codex-Max"), ("amazon", "Amazon: Nova 2 Lite"), ("mistralai", "Mistral: Ministral 3 14B 2512"), ("mistralai", "Mistral: Ministral 3 8B 2512"),
        ("mistralai", "Mistral: Ministral 3 3B 2512"), ("mistralai", "Mistral: Mistral Large 3 2512"), ("deepseek", "DeepSeek: DeepSeek V3.2"), ("anthropic", "Anthropic: Claude Opus 4.5"),
        ("google", "Google: Nano Banana Pro (Gemini 3 Pro Image Preview)"), ("openai", "OpenAI: GPT-5.1"), ("openai", "OpenAI: GPT-5.1-Codex"), ("openai", "OpenAI: GPT-5.1-Codex-Mini"),
        ("perplexity", "Perplexity: Sonar Pro Search"), ("mistralai", "Mistral: Voxtral Small 24B 2507"), ("openai", "OpenAI: gpt-oss-safeguard-20b"), ("anthropic", "Anthropic: Claude Haiku 4.5"),
        ("qwen", "Qwen: Qwen3 VL 8B Instruct"), ("google", "Google: Nano Banana (Gemini 2.5 Flash Image)"), ("qwen", "Qwen: Qwen3 VL 30B A3B Instruct"), ("z-ai", "Z.ai: GLM 4.6"),
        ("anthropic", "Anthropic: Claude Sonnet 4.5"), ("deepseek", "DeepSeek: DeepSeek V3.2 Exp"), ("thedrummer", "TheDrummer: Cydonia 24B V4.1"), ("relace", "Relace: Relace Apply 3"),
        ("qwen", "Qwen: Qwen3 VL 235B A22B Instruct"), ("deepseek", "DeepSeek: DeepSeek V3.1 Terminus"), ("qwen", "Qwen: Qwen3 Coder Flash"), ("qwen", "Qwen: Qwen3 Next 80B A3B Instruct"),
        ("deepseek", "DeepSeek: DeepSeek V3.1"), ("openai", "OpenAI: GPT-5"), ("openai", "OpenAI: GPT-5 Mini"), ("openai", "OpenAI: GPT-5 Nano"),
        ("openai", "OpenAI: gpt-oss-120b"), ("openai", "OpenAI: gpt-oss-20b"), ("anthropic", "Anthropic: Claude Opus 4.1"), ("mistralai", "Mistral: Codestral 2508"),
        ("qwen", "Qwen: Qwen3 Coder 30B A3B Instruct"), ("qwen", "Qwen: Qwen3 30B A3B Instruct 2507"), ("z-ai", "Z.ai: GLM 4.5 Air"), ("qwen", "Qwen: Qwen3 Coder 480B A35B"),
        ("bytedance", "ByteDance: UI-TARS 7B"), ("google", "Google: Gemini 2.5 Flash Lite"), ("qwen", "Qwen: Qwen3 235B A22B Instruct 2507"), ("cognitivecomputations", "Venice: Uncensored"),
        ("tngtech", "TNG: DeepSeek R1T2 Chimera"), ("morph", "Morph: Morph V3 Large"), ("morph", "Morph: Morph V3 Fast"), ("mistralai", "Mistral: Mistral Small 3.2 24B"),
        ("google", "Google: Gemini 2.5 Pro Preview 06-05"), ("deepseek", "DeepSeek: R1 0528"), ("meta-llama", "Meta: Llama Guard 4 12B"), ("qwen", "Qwen: Qwen3 30B A3B"),
        ("qwen", "Qwen: Qwen3 14B"), ("qwen", "Qwen: Qwen3 32B"), ("openai", "OpenAI: GPT-4.1"), ("openai", "OpenAI: GPT-4.1 Mini"),
        ("openai", "OpenAI: GPT-4.1 Nano"), ("meta-llama", "Meta: Llama 4 Maverick"), ("meta-llama", "Meta: Llama 4 Scout"), ("deepseek", "DeepSeek: DeepSeek V3 0324"),
        ("mistralai", "Mistral: Mistral Small 3.1 24B"), ("google", "Google: Gemma 3 4B"), ("google", "Google: Gemma 3 12B"), ("cohere", "Cohere: Command A"),
        ("rekaai", "Reka Flash 3"), ("google", "Google: Gemma 3 27B"), ("thedrummer", "TheDrummer: Skyfall 36B V2"), ("perplexity", "Perplexity: Sonar Reasoning Pro"),
        ("perplexity", "Perplexity: Sonar Pro"), ("perplexity", "Perplexity: Sonar Deep Research"), ("aion-labs", "AionLabs: Aion-RP 1.0 (8B)"), ("qwen", "Qwen: Qwen2.5 VL 72B Instruct"),
        ("qwen", "Qwen: Qwen-Plus"), ("mistralai", "Mistral: Mistral Small 3"), ("perplexity", "Perplexity: Sonar"), ("microsoft", "Microsoft: Phi 4"),
        ("deepseek", "DeepSeek: DeepSeek V3"), ("cohere", "Cohere: Command R7B (12-2024)"), ("meta-llama", "Meta: Llama 3.3 70B Instruct"), ("amazon", "Amazon: Nova Lite 1.0"),
        ("amazon", "Amazon: Nova Micro 1.0"), ("amazon", "Amazon: Nova Pro 1.0"), ("openai", "OpenAI: GPT-4o (2024-11-20)"), ("qwen", "Qwen2.5 Coder 32B Instruct"),
        ("thedrummer", "TheDrummer: UnslopNemo 12B"), ("meta-llama", "Meta: Llama 3.2 3B Instruct"), ("qwen", "Qwen2.5 72B Instruct"), ("cohere", "Cohere: Command R (08-2024)"),
        ("cohere", "Cohere: Command R+ (08-2024)"), ("sao10k", "Sao10K: Llama 3 8B Lunaris"), ("openai", "OpenAI: GPT-4o (2024-08-06)"), ("meta-llama", "Meta: Llama 3.1 70B Instruct"),
        ("meta-llama", "Meta: Llama 3.1 8B Instruct"), ("mistralai", "Mistral: Mistral Nemo"), ("openai", "OpenAI: GPT-4o-mini"), ("openai", "OpenAI: GPT-4o-mini (2024-07-18)"),
        ("google", "Google: Gemma 2 27B"), ("openai", "OpenAI: GPT-4o"), ("openai", "OpenAI: GPT-4o (2024-05-13)"), ("gryphe", "MythoMax 13B"),
    ]

    private func source(_ id: String) -> FeedSource {
        let all = FeedSource.catalog + NewsVoice.catalog.compactMap(\.feed)
        if let existing = all.first(where: { $0.id == id }) { return existing }
        let provider: Provider? = switch id {
        case "claude": .claude
        case "grok-build", "xai-blog": .grok
        case "deepseek-blog": .deepseek
        case "moonshot-blog": .moonshot
        case "minimax-blog": .minimax
        default: nil
        }
        return FeedSource(id: id, name: id, url: URL(string: "https://\(id).example/rss.xml")!, provider: provider, kind: .officialAnnouncement)
    }

    private func item(_ id: String, _ title: String, _ source: FeedSource, link: URL? = nil, excerpt: String? = nil, refs: [URL]? = nil) -> FeedItem {
        let date = now.addingTimeInterval(-7200)
        return FeedItem(
            id: id,
            title: title,
            link: link ?? URL(string: "https://\(source.id).example/p/\(id)"),
            published: date,
            source: source.name,
            sourceID: source.id,
            kind: source.kind,
            publisherPublishedAt: date,
            excerpt: excerpt ?? String(repeating: "Detailed analysis of the model release. ", count: 15),
            excerptIsPlainText: true,
            referencedURLs: refs
        )
    }

    private func release(_ vendor: String, _ name: String, index: Int) -> ModelRelease {
        ModelRelease(
            id: "\(vendor)/m-\(index)",
            name: name,
            vendor: vendor,
            created: now.addingTimeInterval(-43_200),
            contextLength: 200_000,
            promptPrice: 2,
            completionPrice: 6,
            expires: nil
        )
    }

    private static let cases: [TableCase] = {
        let voice = "voice-simonw"
        return [
            .init(group: "x9-review", kind: .launch(title: "Introducing OpenAI o3 and o4-mini", source: "openai-news"), expected: true),
            .init(group: "x9-review", kind: .launch(title: "Introducing OpenAI GPT-5", source: "openai-news"), expected: true),
            .init(group: "x9-review", kind: .launch(title: "Introducing o3", source: "openai-news"), expected: true),
            .init(group: "x9-review", kind: .launch(title: "Introducing Google Gemini 3 Pro", source: "gemini"), expected: true),
            .init(group: "x9-review", kind: .launch(title: "Introducing Anthropic Claude Opus 7", source: "claude"), expected: true),
            .init(group: "x9-review", kind: .launch(title: "Gemini 3 Pro: our most intelligent model yet", source: "gemini"), expected: true),
            .init(group: "x9-review", kind: .launch(title: "Introducing Gemini coding assistant", source: "gemini"), expected: false),
            .init(group: "x9-review", kind: .launch(title: "Introducing Gemini fast mode", source: "gemini"), expected: false),
            .init(group: "x9-review", kind: .launch(title: "Gemini Plus is now available", source: "gemini"), expected: false),
            .init(group: "x9-tests", kind: .launch(title: "Introducing Claude Opus 7", source: "claude"), expected: true),
            .init(group: "x9-tests", kind: .launch(title: "Claude Opus 7 is now available", source: "claude"), expected: true),
            .init(group: "x9-tests", kind: .launch(title: "Meet Claude Sonnet 7", source: "claude"), expected: true),
            .init(group: "x9-tests", kind: .launch(title: "Claude Opus 7", source: "claude"), expected: true),
            .init(group: "x9-tests", kind: .launch(title: "Introducing GPT\u{2011}7 Cyber", source: "openai-news"), expected: true),
            .init(group: "x9-tests", kind: .launch(title: "How we evaluate Claude Opus 7", source: "claude"), expected: false),
            .init(group: "x9-tests", kind: .launch(title: "Claude Opus 7 is now available in Tool B", source: "copilot"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Gemini Decision 2: A frontier decision model", source: "deepmind"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Introducing Gemini 4 Neon", source: "deepmind"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Introducing Gemini 4 Live & Gemini 4 Live Translate", source: "deepmind"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Introducing Gemini 4 Hydrogen", source: "deepmind"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Gemini 4 Carbon is now available", source: "deepmind"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Gemini Omni 1.2 Flash: Fast and cost-effective with longer clips", source: "deepmind"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Gemini 4 Carbon: Our next frontier model", source: "deepmind"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "How Gemini 4 is helping scientists accelerate their research", source: "deepmind"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Gemini Robotics 2.5 accelerates real-world general dexterity", source: "deepmind"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Introducing Mistral Large 4", source: "mistral-news"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Introducing Mistral OCR 4", source: "mistral-news"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "GLM-5.4 is now available on Mistral Cloud, on day zero.", source: "mistral-news"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Introducing GPT\u{2011}6.2 Cyber and cyber-critical models in Daybreak", source: "openai-news"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "Introducing GPT-Live-1.2 with full-duplex video", source: "openai-news"), expected: true),
            .init(group: "x9-corpus", kind: .launch(title: "The new ChatGPT for Financial Services gets smarter with GPT-6.3 Astra", source: "openai-news"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Hebbia gets the right answer in 40% fewer steps with GPT-6.3", source: "openai-news"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Retiring GPT-5.6 Sol and Terra in Codex", source: "codex-changelog"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Claude Opus 5.6 and Claude Sonnet 5.6 in GitHub Copilot", source: "copilot"), expected: false),
            .init(group: "x9-corpus", kind: .launch(title: "Accelerating science's simulation engines with Gemini 4", source: "antigravity-blog"), expected: false),

            .init(group: "x9-review", kind: .fold(a: "Introducing GPT-5", sourceA: "openai-news", b: "GPT-5 coding benchmarks", sourceB: voice, sameLink: true), expected: true),
            .init(group: "x9-review", kind: .fold(a: "Introducing GPT-5", sourceA: "openai-news", b: "GPT-5 coding benchmarks", sourceB: voice), expected: true),
            .init(group: "x9-review", kind: .fold(a: "Introducing Gemini 3 Pro", sourceA: "gemini", b: "Gemini 3 Pro fast impressions", sourceB: voice), expected: true),
            .init(group: "x9-review", kind: .fold(a: "Introducing Claude Opus 4-5", sourceA: "claude", b: "Claude-Opus-4-5 first impressions", sourceB: voice), expected: true),
            .init(group: "x9-tests", kind: .fold(a: "Introducing Gemini 3 Pro", sourceA: "gemini", b: "Gemini 3 Flash first impressions", sourceB: voice), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing Gemini 3 Pro", sourceA: "gemini", b: "Gemini 3 Pro first impressions", sourceB: voice), expected: true),
            .init(group: "x9-tests", kind: .fold(a: "Introducing Grok 5 mini", sourceA: "grok-build", b: "Grok 5 heavy first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-7", sourceA: "openai-news", b: "GPT-7 mini first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-7 mini", sourceA: "openai-news", b: "GPT-7 nano first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-7", sourceA: "openai-news", b: "GPT-7 Cyber first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini 3 Flash", sourceA: "gemini", b: "Gemini 3 Flash-Lite first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini Flash 3", sourceA: "gemini", b: "Gemini Flash 4 first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini 4 Argon", sourceA: "gemini", b: "Gemini 4 Neon first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini 4 Argon", sourceA: "gemini", b: "Gemini 4 Xenon first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-6.2 Sol", sourceA: "openai-news", b: "GPT-6.2 Astra first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "GPT-6.2 Astra first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-6.2 Sol", sourceA: "openai-news", b: "GPT-6.2 Sol Pro first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "GPT-6.3 Luna first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-6.1 Sol", sourceA: "openai-news", b: "GPT-6.1 Terra first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing GPT-6.2 Sol", sourceA: "openai-news", b: "GPT-6.2 Sol Ultrafast first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Claude Opus 7", sourceA: "claude", b: "Claude Sonnet 7 first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Claude Opus 5.6", sourceA: "claude", b: "Claude Opus 5.5 first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini Omni 1.2 Flash", sourceA: "gemini", b: "Gemini Omni 2 Flash first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini 4 Live", sourceA: "gemini", b: "Gemini 4 Neon first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini Live 1", sourceA: "gemini", b: "Gemini Live 2 first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini 3.7 Flash", sourceA: "gemini", b: "Gemini 3.6 Flash first impressions", sourceB: voice), expected: false),
            .init(group: "x9-siblings", kind: .fold(a: "Introducing Gemini 3 Pro", sourceA: "gemini", b: "Gemini 3 Pro Image first impressions", sourceB: voice), expected: false),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing Claude Opus 5.6 and Claude Sonnet 5.6", sourceA: "claude", b: "[AINews] Claude Opus 5.6 and Sonnet 5.6 deliver SOTA LLM -and- 10x drop in cost of intelligence", sourceB: voice), expected: true),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing Claude Opus 5.6 and Claude Sonnet 5.6", sourceA: "claude", b: "Claude 5.6 Sonnet and Opus, provided Anthropic will let them work for you", sourceB: voice), expected: true),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing Claude Fable 5.2", sourceA: "claude", b: "Fable 5.2 and Jagged AGI", sourceB: voice), expected: true),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "GPT-6.3 Astra is a beast at video creation and 3D modeling", sourceB: voice), expected: true),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "GPT-6.3 Astra", sourceB: voice), expected: true),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "[AINews] GPT-6.3 Astra: OpenAI's 11th Birthday gift is smarter, 3x cheaper", sourceB: voice), expected: true),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "GPT 6.2 Astra Solves a Historical Mystery", sourceB: voice), expected: false),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "Sign of the future: GPT-5.5", sourceB: voice), expected: false),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing GPT-6.3 Astra", sourceA: "openai-news", b: "[AINews] GPT-6.3 Unshreds Paper and Shreds Minds", sourceB: voice), expected: false),
            .init(group: "x9-corpus", kind: .fold(a: "Introducing Gemini 4 Neon", sourceA: "deepmind", b: "Three Years from GPT-3 to Gemini 3", sourceB: voice), expected: false),
            .init(group: "x9-corpus", kind: .fold(a: "Gemini 4 Carbon: Our next frontier model", sourceA: "deepmind", b: "Gemini 4 Hydrogen notes", sourceB: voice), expected: false),
            .init(group: "x9-corpus", kind: .fold(a: "Mistral 5. Nano and Flash", sourceA: "mistral-news", b: "Mistral 5 Nano on a phone", sourceB: voice), expected: true),

            .init(group: "x9-tests", kind: .launch(title: "Introducing Gemini CLI 2", source: "gemini"), expected: false),
            .init(group: "x9-tests", kind: .launch(title: "How Gemini 3 Pro reads maps", source: "gemini"), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing GPT-7", sourceA: "openai-news", b: "GPT-7 Luna first impressions", sourceB: voice), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing GPT-7 Sol", sourceA: "openai-news", b: "GPT-7 Astra first impressions", sourceB: voice), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing GPT-7 Sol", sourceA: "openai-news", b: "GPT-7 Sol Pro first impressions", sourceB: voice), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing GPT-7 Sol", sourceA: "openai-news", b: "GPT-7 Luna first impressions", sourceB: voice), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing GPT-7", sourceA: "openai-news", b: "GPT-7 pro first impressions", sourceB: voice), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing GPT-7 Luna", sourceA: "openai-news", b: "GPT-7 Terra first impressions", sourceB: voice), expected: false),
            .init(group: "x9-tests", kind: .fold(a: "Introducing GPT Flash 7", sourceA: "openai-news", b: "GPT Flash 8 in the desktop app", sourceB: "codex-changelog"), expected: false),

            .init(group: "r11-f1", kind: .fold(a: "Introducing GPT-5", sourceA: "openai-news", b: "GPT-5 code benchmarks", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .fold(a: "Introducing Claude Opus 4.5", sourceA: "claude", b: "Claude Opus 4.5 chat review", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .fold(a: "Introducing GPT-5", sourceA: "openai-news", b: "GPT-5 thinking review", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .fold(a: "Introducing GPT-5", sourceA: "openai-news", b: "GPT-5 search benchmarks", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .fold(a: "Introducing Gemini 3 Pro", sourceA: "gemini", b: "Gemini 3 Pro First Impressions", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .fold(a: "Introducing GPT-5", sourceA: "openai-news", b: "GPT-5 System Card", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .fold(a: "Introducing Claude Opus 4.5", sourceA: "claude", b: "Claude Opus 4.5 Is Now Available", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .fold(a: "Introducing Gemini 3 Pro", sourceA: "gemini", b: "We just launched Gemini 3 Pro. Today it rolls out to every developer.", sourceB: voice), expected: true),
            .init(group: "r11-f1", kind: .covers(title: "Major update today", source: "gemini", excerpt: "We just launched Gemini 3 Pro. Today it rolls out to every developer.", vendor: "google", model: "Google: Gemini 3 Pro"), expected: true),
            .init(group: "r11-f1", kind: .covers(title: "Gemini 3 Pro Is Now Available", source: "gemini", vendor: "google", model: "Google: Gemini 3 Pro"), expected: true),
            .init(group: "r11-f1", kind: .covers(title: "Introducing Gemini 3 Pro", source: "gemini", vendor: "google", model: "Google: Gemini 3 Flash"), expected: false),

            .init(group: "r11-f2", kind: .launch(title: "Introducing OpenAI o3", source: "openai-news"), expected: true),
            .init(group: "r11-f2", kind: .launch(title: "Introducing o4-mini", source: "openai-news"), expected: true),
            .init(group: "r11-f2", kind: .launch(title: "Introducing GPT-4o", source: "openai-news"), expected: true),
            .init(group: "r11-f2", kind: .launch(title: "Introducing Mistral Large 5", source: "mistral-news"), expected: true),
            .init(group: "r11-f2", kind: .launch(title: "Introducing Gemini Flash 3", source: "gemini"), expected: true),
            .init(group: "r11-f2", kind: .launch(title: "Introducing MiniMax M2", source: "minimax-blog"), expected: true),
            .init(group: "r11-f2", kind: .fold(a: "Introducing GPT-7", sourceA: "openai-news", b: "GPT-7 first impressions", sourceB: voice, linksOfficial: true), expected: true),
            .init(group: "r11-f2", kind: .fold(a: "Introducing Claude 3.7 Sonnet", sourceA: "claude", b: "Sonnet 3.7 benchmarks", sourceB: voice), expected: true),
            .init(group: "r11-f2", kind: .launch(title: "Introducing Claude 4", source: "claude"), expected: true),
            .init(group: "r11-f2", kind: .fold(a: "Introducing Claude 4", sourceA: "claude", b: "Claude 4 first impressions", sourceB: voice), expected: true),
            .init(group: "r11-f2", kind: .fold(a: "Introducing Gemini 3 Flash", sourceA: "gemini", b: "Gemini 3 Flash Preview benchmarks", sourceB: voice), expected: true),
            .init(group: "r11-f2", kind: .fold(a: "Introducing Gemini 2.5 Pro", sourceA: "gemini", b: "Gemini 2.5 Pro Preview 06-05 review", sourceB: voice), expected: true),
            .init(group: "r11-f2", kind: .fold(a: "Introducing Gemini Plum", sourceA: "gemini", b: "Gemini Plum first impressions", sourceB: voice, linksOfficial: true), expected: true),
            .init(group: "r11-f2", kind: .fold(a: "Introducing Gemini 3 Pro", sourceA: "gemini", b: "Gemini 3 Flash review", sourceB: voice, linksOfficial: true), expected: false),

            .init(group: "r11-f3", kind: .fold(a: "How to command a fleet of coding agents", sourceA: "openai-news", b: "Why you should command a single agent first", sourceB: voice), expected: false),
            .init(group: "r11-f3", kind: .fold(a: "Step 3: configure your sandbox", sourceA: "openai-news", b: "Step 3 in our security guide", sourceB: voice), expected: false),
            .init(group: "r11-f3", kind: .fold(a: "Introducing deep research workflows", sourceA: "openai-news", b: "Deep research tips for teams", sourceB: voice), expected: false),
            .init(group: "r11-f3", kind: .fold(a: "Announcing MCP v2 specification", sourceA: "openai-news", b: "MCP v2 migration guide", sourceB: voice), expected: false),
            .init(group: "r11-f3", kind: .launch(title: "Introducing deep research workflows", source: "openai-news"), expected: false),
            .init(group: "r11-f3", kind: .launch(title: "Step 3: configure your sandbox", source: "openai-news"), expected: false),
            .init(group: "r11-f3", kind: .launch(title: "Announcing MCP v2 specification", source: "openai-news"), expected: false),
            .init(group: "r11-f3", kind: .launch(title: "Introducing Cohere Command A", source: "cohere-blog"), expected: true),
            .init(group: "r11-f3", kind: .fold(a: "Introducing Cohere Command A", sourceA: "cohere-blog", b: "Cohere Command A benchmarks", sourceB: voice), expected: true),
            .init(group: "r11-f3", kind: .fold(a: "Step 5: deploy your agent", sourceA: "openai-news", b: "Step 5 checklist for teams", sourceB: voice), expected: false),
            .init(group: "r11-f3", kind: .launch(title: "Introducing StepFun Step 5", source: "stepfun-blog"), expected: true),
            .init(group: "r11-f3", kind: .fold(a: "Introducing StepFun Step 5", sourceA: "stepfun-blog", b: "StepFun Step 5 first impressions", sourceB: voice), expected: true),

            .init(group: "r11-f4", kind: .launch(title: "o3 is here", source: "openai-news"), expected: true),
            .init(group: "r11-f4", kind: .fold(a: "o3 is here", sourceA: "openai-news", b: "o3 first impressions", sourceB: voice), expected: true),
            .init(group: "r11-f4", kind: .launch(title: "Workspace updates for teams", source: "openai-news"), expected: false),

            .init(group: "vendor-openai", kind: .launch(title: "GPT-4o-mini is now available", source: "openai-news"), expected: true),
            .init(group: "vendor-openai", kind: .fold(a: "Introducing GPT-4o", sourceA: "openai-news", b: "GPT-4o-mini coding benchmarks", sourceB: voice), expected: false),
            .init(group: "vendor-openai", kind: .fold(a: "Introducing GPT-4o", sourceA: "openai-news", b: "GPT-4o (2024-11-20) review", sourceB: voice), expected: true),
            .init(group: "vendor-openai", kind: .fold(a: "Introducing OpenAI o3", sourceA: "openai-news", b: "o3-mini first impressions", sourceB: voice), expected: false),
            .init(group: "vendor-openai", kind: .launch(title: "Introducing OpenAI Voyager", source: "openai-news"), expected: false),

            .init(group: "vendor-anthropic", kind: .launch(title: "Introducing Claude Haiku 4.5", source: "claude"), expected: true),
            .init(group: "vendor-anthropic", kind: .fold(a: "Introducing Claude Haiku 4.5", sourceA: "claude", b: "Haiku 4.5 speed benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-anthropic", kind: .fold(a: "Introducing Claude Opus 4.5", sourceA: "claude", b: "Claude Haiku 4.5 speed benchmarks", sourceB: voice), expected: false),
            .init(group: "vendor-anthropic", kind: .launch(title: "Introducing Claude Mythos 5.2", source: "claude"), expected: true),

            .init(group: "vendor-google", kind: .launch(title: "Introducing Gemini Helium", source: "deepmind"), expected: true),
            .init(group: "vendor-google", kind: .fold(a: "Introducing Gemini Helium", sourceA: "deepmind", b: "Gemini Helium in Google Antigravity", sourceB: "antigravity-blog"), expected: true),
            .init(group: "vendor-google", kind: .launch(title: "Lyria 4: Evolving music generation into co-production", source: "deepmind"), expected: true),
            .init(group: "vendor-google", kind: .fold(a: "Nano Banana 3 brings precise creative control to your images", sourceA: "deepmind", b: "Nano Banana 3 in Google Antigravity", sourceB: "antigravity-blog"), expected: true),
            .init(group: "vendor-google", kind: .fold(a: "Introducing Gemma 4 31B", sourceA: "deepmind", b: "Gemma 4 31B local benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-google", kind: .fold(a: "Introducing Gemma 4 31B", sourceA: "deepmind", b: "Gemma 3 27B local benchmarks", sourceB: voice), expected: false),
            .init(group: "vendor-google", kind: .launch(title: "14 of the top Nano Banana trends of 2026", source: "gemini"), expected: false),

            .init(group: "vendor-xai", kind: .launch(title: "Introducing Grok 4.7", source: "xai-blog"), expected: true),
            .init(group: "vendor-xai", kind: .fold(a: "Introducing Grok 4.7", sourceA: "xai-blog", b: "Grok 4.7 coding benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-xai", kind: .fold(a: "Introducing Grok 4.7", sourceA: "xai-blog", b: "Grok 4.6 coding benchmarks", sourceB: voice), expected: false),
            .init(group: "vendor-xai", kind: .fold(a: "Introducing Grok 4.20", sourceA: "xai-blog", b: "Grok 4.20 Multi-Agent first impressions", sourceB: voice), expected: false),

            .init(group: "vendor-deepseek", kind: .launch(title: "Introducing DeepSeek V3.2", source: "deepseek-blog"), expected: true),
            .init(group: "vendor-deepseek", kind: .fold(a: "Introducing DeepSeek V4.1 Flash", sourceA: "deepseek-blog", b: "Latest open artifacts (#25): DeepSeek V4.1 Flash 1017, American-made models", sourceB: "voice-interconnects"), expected: true),
            .init(group: "vendor-deepseek", kind: .fold(a: "Introducing DeepSeek V3", sourceA: "deepseek-blog", b: "DeepSeek V3 0324 benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-deepseek", kind: .fold(a: "Introducing DeepSeek V3.1", sourceA: "deepseek-blog", b: "DeepSeek V3.1 Terminus benchmarks", sourceB: voice), expected: false),
            .init(group: "vendor-deepseek", kind: .launch(title: "Introducing DeepSeek R1", source: "deepseek-blog"), expected: true),
            .init(group: "vendor-deepseek", kind: .fold(a: "Introducing DeepSeek R1", sourceA: "deepseek-blog", b: "DeepSeek R1 reasoning benchmarks", sourceB: voice), expected: true),

            .init(group: "vendor-mistral", kind: .fold(a: "Introducing Mistral Large 4", sourceA: "mistral-news", b: "Mistral Large 4 review", sourceB: voice), expected: true),
            .init(group: "vendor-mistral", kind: .fold(a: "Introducing Mistral Large 3", sourceA: "mistral-news", b: "Mistral Large 3 2512 benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-mistral", kind: .fold(a: "Introducing Mistral 5 Flash", sourceA: "mistral-news", b: "Mistral 5 Nano benchmarks", sourceB: voice), expected: false),
            .init(group: "vendor-mistral", kind: .launch(title: "Voxtral 3", source: "mistral-news"), expected: true),
            .init(group: "vendor-mistral", kind: .launch(title: "Introducing Mistral Crash Dynamics.", source: "mistral-news"), expected: false),

            .init(group: "vendor-zai", kind: .launch(title: "Introducing GLM-5.4", source: "zai"), expected: true),
            .init(group: "vendor-zai", kind: .fold(a: "Introducing GLM-5.4", sourceA: "zai", b: "GLM-5.4: Toward Generalized Coding with Our First Loop Transformer", sourceB: voice), expected: true),
            .init(group: "vendor-zai", kind: .fold(a: "Introducing GLM 5.3", sourceA: "zai", b: "GLM 5.3 Prime review", sourceB: voice), expected: false),
            .init(group: "vendor-zai", kind: .fold(a: "Introducing GLM 4.7", sourceA: "zai", b: "GLM 4.7 Flash benchmarks", sourceB: voice), expected: false),

            .init(group: "vendor-moonshot", kind: .launch(title: "Introducing Kimi K3.1 Pro", source: "moonshot-blog"), expected: true),
            .init(group: "vendor-moonshot", kind: .fold(a: "Introducing Kimi K3.1 Pro", sourceA: "moonshot-blog", b: "Podcast: Kimi K3.1 Pro, the new cyber reality", sourceB: "voice-interconnects"), expected: true),
            .init(group: "vendor-moonshot", kind: .fold(a: "Introducing Kimi K3", sourceA: "moonshot-blog", b: "Kimi K3.1 Pro review", sourceB: voice), expected: false),

            .init(group: "vendor-minimax", kind: .launch(title: "Introducing MiniMax M4", source: "minimax-blog"), expected: true),
            .init(group: "vendor-minimax", kind: .fold(a: "Introducing MiniMax M4", sourceA: "minimax-blog", b: "MiniMax M4 coding review", sourceB: voice), expected: true),
            .init(group: "vendor-minimax", kind: .fold(a: "Introducing MiniMax M3", sourceA: "minimax-blog", b: "MiniMax M3.1 Flash benchmarks", sourceB: voice), expected: false),

            .init(group: "vendor-qwen", kind: .launch(title: "Introducing Qwen4 Max", source: "qwen-blog"), expected: true),
            .init(group: "vendor-qwen", kind: .fold(a: "Introducing Qwen4 Max", sourceA: "qwen-blog", b: "Qwen4 Max coding benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-qwen", kind: .fold(a: "Introducing Qwen3.5 Plus", sourceA: "qwen-blog", b: "Qwen3.5 Plus 2026-04-20 review", sourceB: voice), expected: true),
            .init(group: "vendor-qwen", kind: .fold(a: "Introducing Qwen3.7 Flash", sourceA: "qwen-blog", b: "Qwen3.7 Max benchmarks", sourceB: voice), expected: false),

            .init(group: "vendor-meta", kind: .launch(title: "Introducing Meta Llama 4 Maverick", source: "meta-blog"), expected: true),
            .init(group: "vendor-meta", kind: .fold(a: "Introducing Llama 4 Maverick", sourceA: "meta-blog", b: "Llama 4 Maverick benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-meta", kind: .fold(a: "Introducing Llama 4 Maverick", sourceA: "meta-blog", b: "Llama 4 Scout benchmarks", sourceB: voice), expected: false),
            .init(group: "vendor-meta", kind: .launch(title: "Introducing Meta Muse Spark 1.3", source: "meta-blog"), expected: true),

            .init(group: "vendor-nvidia", kind: .launch(title: "Introducing NVIDIA Nemotron 3 Ultra", source: "nvidia-blog"), expected: true),
            .init(group: "vendor-nvidia", kind: .fold(a: "Introducing Nemotron 3 Ultra", sourceA: "nvidia-blog", b: "Nemotron 3 Ultra inference benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-nvidia", kind: .fold(a: "Introducing Nemotron 3 Super", sourceA: "nvidia-blog", b: "Nemotron 3 Ultra inference benchmarks", sourceB: voice), expected: false),

            .init(group: "vendor-amazon", kind: .launch(title: "Introducing Amazon Nova 2 Lite", source: "amazon-blog"), expected: true),
            .init(group: "vendor-amazon", kind: .fold(a: "Introducing Amazon Nova 2 Lite", sourceA: "amazon-blog", b: "Amazon Nova 2 Lite pricing review", sourceB: voice), expected: true),
            .init(group: "vendor-amazon", kind: .fold(a: "Introducing Amazon Ergo", sourceA: "amazon-blog", b: "Amazon Ergo open model impressions", sourceB: "voice-interconnects"), expected: true),

            .init(group: "vendor-cohere", kind: .fold(a: "Introducing Cohere Command A", sourceA: "cohere-blog", b: "Cohere Command R+ benchmarks", sourceB: voice), expected: false),

            .init(group: "vendor-perplexity", kind: .launch(title: "Introducing Perplexity Sonar Pro", source: "perplexity-blog"), expected: true),
            .init(group: "vendor-perplexity", kind: .fold(a: "Introducing Perplexity Sonar Pro", sourceA: "perplexity-blog", b: "Perplexity Sonar Pro search benchmarks", sourceB: voice), expected: true),
            .init(group: "vendor-perplexity", kind: .fold(a: "Introducing Perplexity Sonar Pro", sourceA: "perplexity-blog", b: "Perplexity Sonar Reasoning Pro benchmarks", sourceB: voice), expected: false),

            .init(group: "vendor-microsoft", kind: .launch(title: "Introducing Microsoft Phi 4", source: "microsoft-blog"), expected: true),
            .init(group: "vendor-microsoft", kind: .fold(a: "Introducing Phi 4", sourceA: "microsoft-blog", b: "Phi 4 reasoning benchmarks", sourceB: voice), expected: true),

            .init(group: "vendor-baidu", kind: .launch(title: "Introducing ERNIE 5.5 Flash", source: "baidu-blog"), expected: true),
            .init(group: "vendor-baidu", kind: .fold(a: "Introducing ERNIE 5.5 Flash", sourceA: "baidu-blog", b: "ERNIE-5.5-Flash-Preview review", sourceB: voice), expected: true),
        ]
    }()

    private func evaluate(models: [ModelRelease]) -> (right: Int, missed: [String], falsePositives: [String]) {
        let names = NewsModelNames(models)
        var right = 0
        var missed: [String] = []
        var falsePositives: [String] = []

        for (index, entry) in Self.cases.enumerated() {
            let got: Bool
            let label: String
            switch entry.kind {
            case let .launch(title, sourceID):
                let src = source(sourceID)
                var context = NewsRankingContext(now: now)
                context.names = names
                got = NewsRanking.score(item: item("l\(index)", title, src), source: src, context: context).signals.isModelLaunch
                label = "[\(entry.group)] launch: \(title)"
            case let .fold(a, sourceA, b, sourceB, sameLink, linksOfficial):
                let srcA = source(sourceA), srcB = source(sourceB)
                let sharedURL = URL(string: "https://\(srcA.id).example/official/\(index)")!
                let itemA = item("a\(index)", a, srcA, link: (sameLink || linksOfficial) ? sharedURL : nil)
                let itemB = item("b\(index)", b, srcB, link: sameLink ? sharedURL : nil, refs: linksOfficial ? [sharedURL] : nil)
                got = NewsClustering.fold([itemA, itemB], sources: [srcA, srcB], names: names, now: now).count == 1
                label = "[\(entry.group)] fold: \(a) | \(b)"
            case let .covers(title, sourceID, excerpt, vendor, modelName):
                let src = source(sourceID)
                let candidate = release(vendor, modelName, index: index)
                var context = NewsRankingContext(now: now)
                context.names = names
                let briefing = NewsBriefing.build(
                    models: [candidate],
                    retiring: [],
                    announcements: [item("c\(index)", title, src, excerpt: excerpt)],
                    sources: [src],
                    context: context
                )
                got = briefing.newModels.isEmpty
                label = "[\(entry.group)] covers(\(modelName)): \(title)"
            }
            if got == entry.expected {
                right += 1
            } else if got {
                falsePositives.append(label)
            } else {
                missed.append(label)
            }
        }
        return (right, missed, falsePositives)
    }

    func testModelNameRecognitionTableWithCapturedOpenRouterListAndEmptyList() {
        XCTAssertGreaterThanOrEqual(Self.cases.count, 120)
        let captured = Self.capturedOpenRouterModels.enumerated().map { release($1.vendor, $1.name, index: $0) }

        let withCatalog = evaluate(models: captured)
        XCTAssertEqual(withCatalog.falsePositives, [], "False merges or false launch labels with captured OpenRouter list")
        XCTAssertLessThanOrEqual(
            withCatalog.missed.count * 20,
            Self.cases.count,
            "Missed \(withCatalog.missed.count)/\(Self.cases.count) with captured list (>5%): \(withCatalog.missed.joined(separator: "; "))"
        )

        let withEmpty = evaluate(models: [])
        XCTAssertEqual(withEmpty.falsePositives, [], "False merges or false launch labels with empty list")
        XCTAssertLessThanOrEqual(
            withEmpty.missed.count * 4,
            Self.cases.count,
            "Missed \(withEmpty.missed.count)/\(Self.cases.count) with empty list (>25%): \(withEmpty.missed.joined(separator: "; "))"
        )
    }
}
