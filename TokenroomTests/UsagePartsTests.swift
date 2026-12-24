import Synchronization
import XCTest
@testable import Tokenroom

final class UsagePartsTests: XCTestCase {
    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!

    private func fixture(_ name: String) -> Data {
        try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json"))
    }

    private func summary(_ window: QuotaWindow, checkedAt: Date? = nil, now date: Date? = nil) -> UsagePartsSummary? {
        UsagePartsSummary(window: RelayWindow(window), checkedAt: checkedAt ?? now, now: date ?? now)
    }

    private func usd(_ value: Double) -> String { AmountFormat.text(value, unit: "usd") }

    func testCopilotNamesTheModelsAndWhatWasBilled() throws {
        let usage = try CopilotBilling.usage(from: fixture("copilot-ai-credit-usage"))
        XCTAssertEqual(usage.used, 600.5, accuracy: 0.0001)
        let window = try CopilotBilling.snapshot(used: usage.used, plan: CopilotBilling.plan(named: "Pro"), parts: usage.parts, now: now).windows[0]
        XCTAssertEqual(window.parts, UsageParts(kind: .models, rows: [
            .init(name: "Claude Sonnet 4.5", value: 412.5), .init(name: "GPT-5.1", value: 187.25), .init(name: "Code review", value: 0.75),
        ], billed: 0.008))
        let shown = try XCTUnwrap(summary(window))
        XCTAssertEqual(shown.title, "Credits by model")
        XCTAssertEqual(shown.total, AmountFormat.text(600.5, unit: "credits"))
        XCTAssertEqual(shown.rows.map(\.value), [412.5, 187.25, 0.75].map { AmountFormat.text($0, unit: "") })
        XCTAssertEqual(shown.note, "\(usd(0.01)) billed beyond the plan.")
    }

    func testCopilotRowsThatRepeatAreAddedUpAndTheRestIsOther() throws {
        func item(_ model: String?, _ quantity: Double) -> [String: Any] {
            var item: [String: Any] = ["grossQuantity": quantity, "netAmount": 0]
            item["model"] = model
            return item
        }
        let items = [item("GPT-5.1", 1), item("Claude Opus 4.5", 9), item("GPT-5.1", 7), item("Gemini 3 Pro", 6), item("Grok 4", 5), item("o4-mini", 4), item("GPT-5 mini", 3),
                     item(nil, 2), item("Claude Haiku 4.5", 0)]
        let usage = try CopilotBilling.usage(from: JSONSerialization.data(withJSONObject: ["usageItems": items]))
        XCTAssertEqual(usage.parts?.rows.map(\.name), ["Claude Opus 4.5", "GPT-5.1", "Gemini 3 Pro", "Grok 4", "Other"], "Five rows at most, largest first")
        XCTAssertEqual(usage.parts?.rows.map(\.value), [9, 8, 6, 5, 9])
        XCTAssertNil(usage.parts?.billed, "Nothing billed")
        let five = try CopilotBilling.usage(from: JSONSerialization.data(withJSONObject: ["usageItems": Array(items.prefix(6))]))
        XCTAssertEqual(five.parts?.rows.map(\.name), ["Claude Opus 4.5", "GPT-5.1", "Gemini 3 Pro", "Grok 4", "o4-mini"], "Five models need no Other")
        XCTAssertNil(try CopilotBilling.usage(from: Data(#"{"usageItems":[]}"#.utf8)).parts)
    }

    func testClaudeSharesHaveNoTotalUnlessTheyAddUp() throws {
        let window = try ClaudeParser.snapshot(from: fixture("claude-usage-full"), fetchedAt: now).windows[0]
        XCTAssertEqual(window.parts, UsageParts(kind: .surfaces, rows: [.init(name: "Claude Code", value: 60)]))
        let shown = try XCTUnwrap(summary(window))
        XCTAssertEqual(shown.title, "Where it was used")
        XCTAssertEqual(shown.rows.map(\.value), ["60%"])
        XCTAssertNil(shown.total, "60 isn't the 71% above it")
        XCTAssertEqual(shown.note, "Shares as Claude reports them.")
        var matching = window
        matching.usedPercent = 60
        XCTAssertEqual(summary(matching)?.total, "60%")
        XCTAssertNil(try ClaudeParser.snapshot(from: fixture("claude-usage"), fetchedAt: now).windows[0].parts)
    }

    func testClaudeSharesEndWithTheirWeek() throws {
        var window = try ClaudeParser.snapshot(from: fixture("claude-usage-full"), fetchedAt: now).windows[0]
        let reset = try XCTUnwrap(window.resetsAt)
        XCTAssertTrue(window.applyObservation(used: 72, reset: reset.addingTimeInterval(1), at: now.addingTimeInterval(60), source: "claudeBridge", fetchedAt: now))
        XCTAssertNotNil(window.parts, "The same week")
        XCTAssertTrue(window.applyObservation(used: 1, reset: reset.addingTimeInterval(7 * 86_400), at: now.addingTimeInterval(120), source: "claudeBridge", fetchedAt: now))
        XCTAssertNil(window.parts, "Last week's shares say nothing about this one")

        let direct = try ClaudeParser.snapshot(from: fixture("claude-usage-full"), fetchedAt: now)
        let later = now.addingTimeInterval(3600)
        let bridge = ClaudeBridgeReading(weeklyUsed: 74, weeklyResetsAt: reset, sessionUsed: nil, sessionResetsAt: nil, at: later)
        let merged = try XCTUnwrap(ClaudeClient.combined(direct, bridge, now: later))
        XCTAssertNil(merged.windows[0].parts, "An hour-old share doesn't sit under a new figure")
        let soon = now.addingTimeInterval(600)
        let quick = ClaudeBridgeReading(weeklyUsed: 74, weeklyResetsAt: reset, sessionUsed: nil, sessionResetsAt: nil, at: soon)
        XCTAssertNotNil(ClaudeClient.combined(direct, quick, now: soon)?.windows[0].parts)
    }

    func testOpenRouterShowsItsPeriodsWithoutAddingThem() throws {
        for (name, values) in [("openrouter-limited", [25.5, 8, 1.2]), ("openrouter-unlimited", [61.35, 22.8, 4.1])] {
            let window = try OpenRouterParser.snapshot(from: fixture(name), fetchedAt: now).windows[0]
            let shown = try XCTUnwrap(summary(window), name)
            XCTAssertEqual(shown.rows.map(\.label), ["This month", "This week", "Today"], name)
            XCTAssertEqual(shown.rows.map(\.value), values.map(usd), name)
            XCTAssertNil(shown.total, "Today is already in the week and the month")
        }
        let window = try OpenRouterParser.snapshot(from: fixture("openrouter-limited"), fetchedAt: now).windows[0]
        XCTAssertEqual(summary(window, checkedAt: now, now: now.addingTimeInterval(13 * 3600))?.rows.map(\.label), ["This month", "This week"], "Yesterday's figure isn't today's")
        XCTAssertEqual(summary(window, checkedAt: now, now: now.addingTimeInterval(3 * 86_400))?.rows.map(\.label), ["This month"], "A new week began on Monday")
    }

    func testZaiNamesItsTools() throws {
        let windows = try ZaiParser.snapshot(from: fixture("zai-quota"), fetchedAt: now).windows
        let tools = try XCTUnwrap(windows.first { $0.id == "tools-monthly" })
        XCTAssertEqual(tools.parts, UsageParts(kind: .tools, rows: [.init(name: "Web search", value: 10), .init(name: "Web reader", value: 2)]))
        XCTAssertTrue(windows.filter { $0.id != "tools-monthly" }.allSatisfy { $0.parts == nil })
        let shown = try XCTUnwrap(summary(tools))
        XCTAssertEqual(shown.title, "Uses by tool")
        XCTAssertEqual(shown.rows.map(\.value), ["10", "2"])
        XCTAssertNil(shown.total, "The figure above it is a percentage")
    }

    func testBalancesSplitIntoGrantedAndPaid() throws {
        let deepseek = try DeepSeekParser.snapshot(from: fixture("deepseek-balance"), fetchedAt: now).windows
        let dollars = try XCTUnwrap(summary(deepseek[0]))
        XCTAssertEqual(dollars.rows.map(\.label), ["Paid", "Granted"])
        XCTAssertEqual(dollars.rows.map(\.value), [usd(10.4), usd(2)])
        XCTAssertEqual(dollars.total, usd(12.4))
        XCTAssertNil(deepseek[1].parts, "All of it is paid: the balance says so already")

        let moonshot = try MoonshotParser.snapshot(from: fixture("moonshot-balance"), region: nil, fetchedAt: now).windows[0]
        let shown = try XCTUnwrap(summary(moonshot))
        XCTAssertEqual(shown.rows.map(\.label), ["Granted", "Paid"])
        XCTAssertEqual(shown.total, usd(49.58894))
        var other = moonshot
        other.amount?.remaining = 60
        XCTAssertNil(summary(other)?.total)
    }

    func testNamesThatCouldPointToSomeoneBecomeOther() {
        let unsafe = ["person@private.invalid", "sk-ant-canary-0123456789abcdef", "user_canary_id_999", "/Users/canary", "0f8fad5b-d9cb-469f-a165-70867728950e",
                      "org-canaryPlaceholder", "wrkspc_canary", "proj_canary", "ghp_canaryToken0123456789ABCDEF", String(repeating: "x", count: 60), "", "two\nlines"]
        let parts = UsageParts(kind: .models, items: unsafe.map { ($0, 1) } + [("GPT-5.1", 3)])
        XCTAssertEqual(parts?.rows, [.init(name: "GPT-5.1", value: 3), .init(name: "Other", value: Double(unsafe.count))])
        for name in ["Claude Sonnet 4.5", "GPT-5.3-Codex-Spark", "Code review", "o4-mini", "Gemini 3 Pro (Preview)", "Auto: GPT-5.1"] {
            XCTAssertEqual(UsageParts(kind: .models, items: [(name, 1)])?.rows.first?.name, name)
        }
    }

    private static let identifying = ["org-canaryOrg", "sk-canaryKey", "proj-canary", "user-canary", "acct-canary", "team-canary", "key-canary", "xai-canary",
                                      "wrkspc-canary", "ghp-canary", "0f8fad5b-d9cb-469f-a165-70867728950e", "canary0123456789abcdef"]

    func testZaiToolNamesThatCouldPointToSomeoneNeverLeaveTheParser() throws {
        let details = (Self.identifying.map { ["modelCode": $0, "usage": 5] as [String: Any] }) + [["modelCode": "web-reader", "usage": 9], ["modelCode": "search-prime", "usage": 7]]
        let limit: [String: Any] = ["type": "TIME_LIMIT", "unit": 5, "number": 1, "usage": 1000, "remaining": 900, "percentage": 10, "usageDetails": details]
        let body = try JSONSerialization.data(withJSONObject: ["code": 200, "msg": "ok", "success": true, "data": ["limits": [limit]]])
        let snapshot = try ZaiParser.snapshot(from: body, fetchedAt: now)
        XCTAssertEqual(snapshot.windows[0].parts?.rows, [.init(name: "Web reader", value: 9), .init(name: "Web search", value: 7),
                                                         .init(name: "Other", value: Double(5 * Self.identifying.count))])
        let relay = try RelayEnvelope(producer: "mac", appVersion: "9", checkedAt: now, providers: [RelayProvider(provider: .zai, status: .live(snapshot), checkedAt: now)]).encoded()
        for data in [relay, try JSONEncoder().encode(snapshot)] {
            let text = String(decoding: data, as: UTF8.self).lowercased()
            XCTAssertFalse(text.contains("canary"), text)
            XCTAssertFalse(text.contains("0f8fad5b"), text)
        }
    }

    func testReshapingANameFirstDoesntGetItPastTheFilter() {
        let reshaped = Self.identifying.flatMap { name in
            [name, name.replacingOccurrences(of: "-", with: " ").capitalizedFirst, name.replacingOccurrences(of: "-", with: "."), name.uppercased(),
             name.replacingOccurrences(of: "-", with: ": ")]
        } + ["0f8fad5bd9cb469fa16570867728950e"]
        for kind in [UsageParts.Kind.models, .surfaces, .tools, .periods, .balance] {
            for name in reshaped {
                XCTAssertEqual(UsageParts(kind: kind, items: [(name, 1)])?.rows, [.init(name: "Other", value: 1)], "\(kind) \(name)")
                XCTAssertEqual(UsageParts(kind: kind, rows: [.init(name: name, value: 1)]).rows, [.init(name: "Other", value: 1)], "\(kind) \(name)")
            }
        }
    }

    func testANameSavedBeforeTheFilterIsGoneOnceTheFileIsRead() throws {
        let json = #"{"id":"tools-monthly","kind":"monthly","title":"Web search & tools","used":1,"usedPercent":1,"parts":{"kind":"tools","rows":[{"name":"Web search","value":9},{"name":"Org canaryOrg","value":5},{"name":"0f8fad5b d9cb 469f a165 70867728950e","value":2},{"name":"Other","value":1}]}}"#
        let clean = UsageParts(kind: .tools, rows: [.init(name: "Web search", value: 9), .init(name: "Other", value: 8)])
        let relay = try RelayEnvelope.decoder.decode(RelayWindow.self, from: Data(json.utf8))
        let quota = try JSONDecoder().decode(QuotaWindow.self, from: Data(json.utf8))
        XCTAssertEqual(relay.parts, clean)
        XCTAssertEqual(quota.parts, clean)
        for data in [try RelayEnvelope.encoder.encode(relay), try JSONEncoder().encode(quota)] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("canary"))
        }
    }

    private static let kinds: [UsageParts.Kind] = [.models, .surfaces, .tools, .periods, .balance]

    private func shown(_ name: String, _ kind: UsageParts.Kind) throws -> [String?] {
        let row = try JSONSerialization.data(withJSONObject: ["kind": kind.rawValue, "rows": [["name": name, "value": 3]]])
        return [UsageParts(kind: kind, items: [(name, 3)])?.rows.first?.name, UsageParts(kind: kind, rows: [.init(name: name, value: 3)]).rows.first?.name,
                try JSONDecoder().decode(UsageParts.self, from: row).rows.first?.name]
    }

    func testOnlyNamesKnownToBePublicAreShownHoweverTheyArrive() throws {
        let unknown = ["Acme org-canary", "Prod sk-canary", "Billing key-123", "Acme", "Acme GPT-5.1", "GPT-5.1 for Acme", "GPT-5.1 Acme", "Claude Sonnet 4.5 canary", "Grok/canary",
                       "Claude", "Claude Canary", "Claude Max", "Gemma", "GPT 5551234567", "GPT 555 123 4567", "Claude 1985", "GPT-5.1 @canary", "GPT-5.1\ncanary",
                       "Sonnet-4_canary", "gpt-5.1-0f8fad5b", "o4-mini-canary", "OpenAI", "xAI canary", "Auto: canary", "Team chat", "Key lookup", "Cl\u{0430}ude Sonnet 4.5",
                       "GPT-5.1 GPT-5.1 GPT-5.1 GPT-5.1 GPT-5.1 GPT-5.1", "ft:gpt-4o:acme::canary"]
        for kind in Self.kinds {
            for name in unknown { XCTAssertEqual(try shown(name, kind), ["Other", "Other", "Other"], "\(kind) \(name)") }
        }
        XCTAssertEqual(try shown("GPT-5.1", .tools), ["Other", "Other", "Other"], "A model's name is not a tool's")
        XCTAssertEqual(try shown("Claude Code", .models), ["Other", "Other", "Other"])
    }

    func testPublicModelNamesAreShownAsTheProviderWritesThem() throws {
        for name in ["xAI Grok 4", "xAI: Grok Code Fast 1", "xai-grok-3", "Claude Sonnet 4.5", "Claude Opus 4.5 (Preview)", "Claude Haiku 4.5", "claude-opus-4-5-20251101", "Claude Fable 5.2",
                     "anthropic/claude-sonnet-4.5", "Claude Sonnet 3.7 Thinking", "Claude Sonnet", "Opus 4.5", "GPT-5.1", "GPT-5 mini", "GPT-4o", "GPT-4.1-2025-04-14", "gpt-4-0613",
                     "GPT-5.3-Codex-Spark", "GPT-5.1-Codex-Max", "OpenAI o3", "o4-mini", "o3-deep-research", "Gemini 3 Pro (Preview)", "gemini-2.5-flash-preview-09-2025", "Gemini 3.1 Flash Lite",
                     "Google Gemini 3 Pro", "Grok 4", "Grok 4.1 Fast", "deepseek-chat", "DeepSeek R1", "DeepSeek V3.2", "Kimi K2 Thinking", "GLM-4.6", "GLM-4.5V", "Qwen3 Coder 480B A35B",
                     "Qwen2.5", "Llama 3.3 70B Instruct", "Mistral Large 3", "Codestral 2508", "MiniMax M2", "Auto: GPT-5.1", "Auto: Claude Sonnet 4.5", "Code review"] {
            XCTAssertEqual(try shown(name, .models), [name, name, name])
        }
    }

    func testTheNamesCopilotAndClaudeSendTodayAreShown() throws {
        for name in ["Auto", "Coding agent", "Claude Opus 4.6 (fast mode)", "GPT-6.2 Sol", "GPT-6.2 Astra", "GPT-6.3 Astra", "Gemini 3 Helium", "Gemini 3 Titanium", "Gemini 4 Neon",
                     "Gemini 3 Carbon", "Gemini 3 Hydrogen", "GPT-OSS-120B", "Qwen3-VL-235B-A22B", "GPT-4o-search-preview", "Claude Sonnet 4.5 (1M context)", "Auto: GPT-6.3 Astra",
                     "Grok 4 Fast (Non-Reasoning)"] {
            XCTAssertEqual(try shown(name, .models), [name, name, name])
        }
        for (raw, name) in ["auto": "Auto", "coding agent": "Coding agent"] { XCTAssertEqual(try shown(raw, .models), [name, name, name]) }
        XCTAssertEqual(try shown("Web, desktop & mobile", .surfaces), ["Web, desktop & mobile", "Web, desktop & mobile", "Web, desktop & mobile"])
    }

    private static let looksPrivate = ["Auto canary", "Coding agent canary", "Coding agent: org-canary", "GPT-6.3 Astra canary", "Astra", "Sol Astra", "Claude Sol", "GPT Astra", "Neon",
                                       "canary/gpt-6.3-astra", "ft:gpt-6.3-astra:canary-org::a1b2c3", "GPT-OSS-120B canary-prod", "Claude Opus 4.6 (canary mode)",
                                       "Claude Sonnet 4.5 (canary@private.invalid)", "Web, desktop & mobile canary", "GPT-5.1 10.0.0.12", "Search context", "1M context"]

    func testNamesThatOnlyLookLikeTodaysAreHidden() throws {
        for kind in Self.kinds {
            for name in Self.looksPrivate { XCTAssertEqual(try shown(name, kind), ["Other", "Other", "Other"], "\(kind) \(name)") }
        }
        XCTAssertEqual(try shown("Auto", .surfaces), ["Other", "Other", "Other"])
        XCTAssertEqual(try shown("Web, desktop & mobile", .models), ["Other", "Other", "Other"])
    }

    func testAModelInTheAppsSavedOpenRouterListIsShown() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tokenroom-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(PublicUsageName.savedModels(in: folder), [], "No list yet")
        XCTAssertEqual(PublicUsageName.savedModels(in: nil), [])
        func release(_ id: String, _ name: String) -> ModelRelease {
            ModelRelease(id: id, name: name, vendor: String(id.prefix { $0 != "/" }), created: now)
        }
        var news = NewsCache()
        news.models = [release("openai/gpt-9-orion", "OpenAI: GPT-9 Orion"), release("acme-labs/quasar-2", "Acme Labs: Quasar 2"), release("acme-labs/weaver", "Acme Labs: Weaver"),
                       release("acme-labs/velvet-dusk", "Acme Labs: Velvet Dusk")]
        try RelayEnvelope.encoder.encode(news).write(to: folder.appendingPathComponent(NewsCache.fileName))

        let newer = ["GPT-9 Orion", "gpt-9-orion", "openai/gpt-9-orion", "OpenAI: GPT-9 Orion", "Quasar 2", "GPT-9 Orion (Preview)", "Auto: GPT-9 Orion", "Velvet Dusk"]
        for name in newer { XCTAssertEqual(try shown(name, .models), ["Other", "Other", "Other"], name) }

        let reads = Mutex(0)
        PublicUsageName.useSavedModels {
            reads.withLock { $0 += 1 }
            return PublicUsageName.savedModels(in: folder)
        }
        defer { PublicUsageName.useSavedModels(nil) }
        XCTAssertEqual(try shown("GPT-5.1", .models), ["GPT-5.1", "GPT-5.1", "GPT-5.1"])
        XCTAssertEqual(try shown("Other", .models), ["Other", "Other", "Other"])
        XCTAssertEqual(reads.withLock { $0 }, 0, "The file is only read for a name nothing else explains")
        for name in newer { XCTAssertEqual(try shown(name, .models), [name, name, name]) }
        for kind in Self.kinds {
            for name in Self.looksPrivate + Self.identifying + ["Weaver", "GPT-9 Orion canary", "canary GPT-9 Orion", "GPT-9 Orion Max", "Velvet Dusk canary", "Acme Labs", "Orion"] {
                XCTAssertEqual(try shown(name, kind), ["Other", "Other", "Other"], "\(kind) \(name)")
            }
        }
        XCTAssertEqual(try shown("GPT-9 Orion", .tools), ["Other", "Other", "Other"])
        XCTAssertEqual(reads.withLock { $0 }, 1, "And only once")
    }

    func testDocumentedCodesAndTheirSavedNamesAreShownAlike() throws {
        for (kind, names) in [(UsageParts.Kind.tools, ["search-prime": "Web search", "Web search": "Web search", "web-reader": "Web reader", "Web reader": "Web reader"]),
                              (.surfaces, ["claude_code": "Claude Code", "Claude Code": "Claude Code", "Claude apps": "Claude apps"]),
                              (.periods, ["month": "month", "week": "week", "day": "day"]), (.balance, ["Granted": "Granted", "Paid": "Paid"])] {
            for (raw, name) in names { XCTAssertEqual(try shown(raw, kind), [name, name, name], raw) }
        }
        let json = #"{"kind":"tools","rows":[{"name":"Web search","value":9},{"name":"Image reader","value":4},{"name":"Other","value":1},{"name":"search-prime","value":2}]}"#
        XCTAssertEqual(try JSONDecoder().decode(UsageParts.self, from: Data(json.utf8)).rows, [.init(name: "Web search", value: 11), .init(name: "Other", value: 5)])
    }

    func testThereIsOneOtherRowAtMostAndNeverAnEmptyOne() throws {
        let limit: [String: Any] = ["type": "TIME_LIMIT", "unit": 5, "number": 1, "usage": 100, "remaining": 90, "percentage": 10,
                                    "usageDetails": [["modelCode": "other", "usage": 5], ["modelCode": "user-canary", "usage": 3]]]
        let body = try JSONSerialization.data(withJSONObject: ["code": 200, "msg": "ok", "success": true, "data": ["limits": [limit]]])
        XCTAssertEqual(try ZaiParser.snapshot(from: body, fetchedAt: now).windows.first?.parts?.rows, [.init(name: "Other", value: 8)])
        let json = #"{"kind":"tools","rows":[{"name":"Web search","value":5},{"name":"org-canary","value":0},{"name":"Other","value":0.0004}]}"#
        XCTAssertEqual(try JSONDecoder().decode(UsageParts.self, from: Data(json.utf8)).rows, [.init(name: "Web search", value: 5)])
    }

    func testARowThatRoundsToZeroIsNotShown() throws {
        XCTAssertEqual(UsageParts(kind: .models, items: [("GPT-5.1", 10), (nil, 0.0004)])?.rows, [.init(name: "GPT-5.1", value: 10)])
        XCTAssertEqual(UsageParts(kind: .models, items: [("GPT-5.1", 10), ("o4-mini", 0.0004)])?.rows, [.init(name: "GPT-5.1", value: 10)])
        let names = ["Claude Opus 4.5", "GPT-5.1", "Gemini 3 Pro", "Grok 4", "o4-mini"]
        let five = names.map { (name: Optional($0), value: 1.0) }
        XCTAssertEqual(UsageParts(kind: .models, items: five + [(nil, 0.0004)])?.rows.map(\.name), names, "Nothing left for Other to hold")
        XCTAssertNil(UsageParts(kind: .models, items: [("GPT-5.1", 0.0004)]))
        let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 60, resetsAt: now.addingTimeInterval(86_400),
                                 parts: UsageParts(kind: .surfaces, items: [("Claude Code", 60), ("Claude apps", 0.3)]))
        XCTAssertEqual(try XCTUnwrap(UsagePartsSummary(window: window, checkedAt: now, now: now)).rows.map(\.value), ["60%", "<1%"])
    }

    func testClaudeSharesDontOutliveTheirReadingAfterARelaunch() throws {
        var direct = try ClaudeParser.snapshot(from: fixture("claude-usage-full"), fetchedAt: now)
        let weekly = try XCTUnwrap(direct.windows.first { $0.id == "weekly" }), reset = try XCTUnwrap(weekly.resetsAt)
        direct.windows = [weekly]
        direct.extra = ExtraUsage(title: "Extra usage", amount: QuotaAmount(used: 3, unit: "usd"))
        func bridge(_ minutes: Double) -> ClaudeBridgeReading {
            ClaudeBridgeReading(weeklyUsed: 72 + minutes / 10, weeklyResetsAt: reset, sessionUsed: nil, sessionResetsAt: nil, at: now.addingTimeInterval(minutes * 60))
        }
        let running = try XCTUnwrap(ClaudeClient.combined(direct, bridge(20), now: now.addingTimeInterval(20 * 60)))
        XCTAssertNotNil(running.windows[0].parts, "Twenty minutes old")
        var saved = running
        for minutes in stride(from: 45.0, through: 180, by: 25) {
            saved = try XCTUnwrap(ClaudeClient.combined(nil, bridge(minutes), now: now.addingTimeInterval(minutes * 60), prior: saved))
            XCTAssertNil(saved.windows[0].parts, "\(minutes) minutes after it was read")
            XCTAssertNil(saved.extra, "\(minutes) minutes after it was read")
            XCTAssertEqual(saved.usedPercent, 72 + minutes / 10, accuracy: 0.001)
        }
    }

    func testNoAccountOrKeyNameReachesTheCacheOrTheRelay() throws {
        let canary = "canary-label"
        let body = String(decoding: fixture("openrouter-limited"), as: UTF8.self).replacingOccurrences(of: "masked", with: canary)
        let copilot = String(decoding: fixture("copilot-ai-credit-usage"), as: UTF8.self).replacingOccurrences(of: "octocat-placeholder", with: canary)
        let usage = try CopilotBilling.usage(from: Data(copilot.utf8))
        let snapshots = [
            try OpenRouterParser.snapshot(from: Data(body.utf8), fetchedAt: now),
            try CopilotBilling.snapshot(used: usage.used, plan: CopilotBilling.plan(named: "Pro"), parts: usage.parts, now: now),
        ]
        let providers = snapshots.map { RelayProvider(provider: $0.provider, status: .live($0), checkedAt: now) }
        let envelope = try RelayEnvelope(producer: "mac", appVersion: "9", checkedAt: now, providers: providers).encoded()
        for data in [envelope, try JSONEncoder().encode(snapshots)] {
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(text.contains("parts"))
            XCTAssertFalse(text.contains(canary))
        }
        XCTAssertEqual(try RelayEnvelope.decode(envelope).providers.map { $0.windows[0].parts }, snapshots.map { $0.windows[0].parts })
    }

    func testPartsThatCantBeReadDontFailTheReading() throws {
        for broken in [#""soon""#, "[]", "{}", #"{"kind":"planets","rows":[]}"#, #"{"kind":"models","rows":[{"name":1}]}"#, "null"] {
            let json = #"{"id":"weekly","kind":"weekly","title":"Weekly","used":71,"usedPercent":71,"parts":\#(broken)}"#
            let relay = try RelayEnvelope.decoder.decode(RelayWindow.self, from: Data(json.utf8))
            XCTAssertEqual(relay.used, 71, broken)
            XCTAssertNil(relay.parts, broken)
            XCTAssertNil(try JSONDecoder().decode(QuotaWindow.self, from: Data(json.utf8)).parts, broken)
        }
        for broken in [#""x""#, #"[{"modelCode":7,"usage":"many"}]"#, "{}"] {
            let body = String(decoding: fixture("zai-quota"), as: UTF8.self)
            let start = try XCTUnwrap(body.range(of: #""usageDetails": ["#)), end = try XCTUnwrap(body.range(of: "]", range: start.upperBound..<body.endIndex))
            let changed = body.replacingCharacters(in: start.lowerBound..<end.upperBound, with: #""usageDetails": \#(broken)"#)
            let tools = try ZaiParser.snapshot(from: Data(changed.utf8), fetchedAt: now).windows.last
            XCTAssertEqual(tools?.id, "tools-monthly")
            XCTAssertEqual(tools?.usedPercent ?? 0, 1.2, accuracy: 0.001)
            XCTAssertNil(tools?.parts, broken)
        }
    }

    func testTheExtraFieldsStaySmallInTheRelayAndOnTheWatch() throws {
        let date = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!
        let monthStart = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let days = DailySpend(start: monthStart, totals: (0..<31).map { DailySpend.rounded(1_234.567 + Double($0) * 17.331) })
        let models = UsageParts(kind: .models, items: [("Claude Sonnet 4.5 (Preview)", 4_125.51), ("GPT-5.3-Codex-Spark", 1_870.32), ("Gemini 3 Pro", 660.4),
                                                       ("Code review", 41.2), ("Claude Haiku 4.5", 12.7), ("GPT-5 mini", 3.1)], billed: 128.44)
        let periods = UsageParts(kind: .periods, rows: [.init(name: "month", value: 137.214), .init(name: "week", value: 41.612), .init(name: "day", value: 2.351)])
        func sizes(_ provider: Provider, _ change: (inout RelayWindow) -> Void) throws -> Int {
            var window = RelayWindow(id: "month", kind: "monthly", title: "This month", used: 40, resetsAt: date.addingTimeInterval(43_200), amount: QuotaAmount(used: 42, unit: "usd"))
            func bytes() throws -> Int {
                try RelayEnvelope(producer: "mac", appVersion: "9", checkedAt: date, providers: [
                    RelayProvider(id: provider.rawValue, name: "", shortName: "", monogram: "", tint: "", state: "live", windows: [window]),
                ]).encoded().count
            }
            let before = try bytes()
            change(&window)
            return try bytes() - before
        }
        let month = try sizes(.openaiOrg) { $0.days = days }
        let copilot = try sizes(.copilot) { $0.parts = models }
        let openRouter = try sizes(.openrouter) { $0.parts = periods }
        XCTAssertLessThan(month, 400)
        XCTAssertLessThan(copilot, 400)
        XCTAssertLessThan(openRouter, 200)

        let full = SampleData.cache(now: date)
        var plain = full
        for item in plain.items.indices {
            for window in plain.items[item].provider.windows.indices {
                plain.items[item].provider.windows[window].days = nil
                plain.items[item].provider.windows[window].parts = nil
            }
        }
        func relay(_ cache: ReadingCache) throws -> Int {
            try RelayEnvelope(producer: "mac", appVersion: "9", checkedAt: date, providers: cache.items.map(\.provider)).encoded().count
        }
        func watch(_ cache: ReadingCache) throws -> Int { try XCTUnwrap(WatchHandoff.encodedReadings(cache)).data.count }
        let growth = try (relay: relay(full) - relay(plain), watch: watch(full) - watch(plain))
        print("BYTES month \(month), copilot \(copilot), openrouter \(openRouter), sample relay \(try relay(plain)) + \(growth.relay), sample watch \(try watch(plain)) + \(growth.watch)")
        XCTAssertLessThan(growth.relay, 1_500)
        XCTAssertLessThan(growth.watch, 1_000)
    }
}
