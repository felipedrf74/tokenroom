import XCTest
@testable import Tokenroom

final class OrgSpendTests: XCTestCase {
    private func fixture(_ name: String) -> Data {
        try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json"))
    }

    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!

    func testOpenAICostsSumEveryResultAcrossPages() throws {
        let first = try OpenAICostsParser.page(from: fixture("openai-costs-page1"))
        XCTAssertEqual(first.total, 16, accuracy: 0.0001)
        XCTAssertEqual(first.nextPage, "page_2")
        let second = try OpenAICostsParser.page(from: fixture("openai-costs-page2"))
        XCTAssertEqual(second.total, 4, accuracy: 0.0001)
        XCTAssertNil(second.nextPage)
    }

    func testARefusedProjectKeyIsNamedAsTheWrongKind() throws {
        let openAI = try XCTUnwrap(Provider.openaiOrg.keySpec)
        let message = try XCTUnwrap(openAI.wrongKindMessage(for: "sk-proj-abc"))
        XCTAssertTrue(message.contains("sk-admin-"), message)
        XCTAssertTrue(message.contains("project key"), message)
        XCTAssertNil(openAI.wrongKindMessage(for: "sk-admin-abc"))

        let anthropic = try XCTUnwrap(Provider.anthropicOrg.keySpec)
        XCTAssertNotNil(anthropic.wrongKindMessage(for: "sk-ant-api03-abc"))
        XCTAssertNil(anthropic.wrongKindMessage(for: "sk-ant-admin01-abc"))
        let openAIKeyInAnthropic = try XCTUnwrap(anthropic.wrongKindMessage(for: "sk-proj-abc"))
        XCTAssertFalse(openAIKeyInAnthropic.contains("project key"), openAIKeyInAnthropic)

        XCTAssertNil(try XCTUnwrap(Provider.xaiOrg.keySpec).wrongKindMessage(for: "xai-abc"))
        XCTAssertNil(try XCTUnwrap(Provider.deepseek.keySpec).wrongKindMessage(for: "other"))
    }

    func testAnthropicCostReportIsInCents() throws {
        let page = try AnthropicCostParser.page(from: fixture("anthropic-cost-report"))
        XCTAssertEqual(page.total, 13.345, accuracy: 0.0001)
        XCTAssertNil(page.nextPage)
    }

    func testCostRowsThatCantBeReadFailTheTotal() throws {
        let empty = #"{"has_more":false,"data":[{"start_time":1,"end_time":2,"results":[]},{"starting_at":"a","results":null}]}"#
        XCTAssertEqual(try OpenAICostsParser.page(from: Data(empty.utf8)).total, 0)
        XCTAssertEqual(try AnthropicCostParser.page(from: Data(empty.utf8)).total, 0)

        let openAIRow = #"{"has_more":false,"data":[{"results":[{"amount":{"value":12.5}},{"amount":{"currency":"usd"}}]}]}"#
        XCTAssertThrowsError(try OpenAICostsParser.page(from: Data(openAIRow.utf8))) { XCTAssertEqual($0 as? ProviderError, .parse) }
        let anthropicRow = #"{"has_more":false,"data":[{"results":[{"amount":"100"},{"currency":"USD"}]}]}"#
        XCTAssertThrowsError(try AnthropicCostParser.page(from: Data(anthropicRow.utf8))) { XCTAssertEqual($0 as? ProviderError, .parse) }
        XCTAssertThrowsError(try OpenAICostsParser.page(from: Data(#"{"has_more":false,"data":["bucket"]}"#.utf8))) { XCTAssertEqual($0 as? ProviderError, .parse) }
    }

    func testACostBucketWithoutResultsIsNotATotal() throws {
        for body in [#"{"data":[{}],"has_more":false}"#, #"{"has_more":false,"data":[{"results":[{"amount":{"value":12.5}}]},{"start_time":1}]}"#] {
            XCTAssertThrowsError(try OpenAICostsParser.page(from: Data(body.utf8)), body) { XCTAssertEqual($0 as? ProviderError, .parse) }
        }
        for body in [#"{"data":[{}],"has_more":false}"#, #"{"has_more":false,"data":[{"results":[{"amount":"100"}]},{"starting_at":"a"}]}"#] {
            XCTAssertThrowsError(try AnthropicCostParser.page(from: Data(body.utf8)), body) { XCTAssertEqual($0 as? ProviderError, .parse) }
        }
    }

    func testXAIAmountsThatCantBeReadAreNotZero() throws {
        XCTAssertThrowsError(try XAIBillingParser.prepaidCredits(from: Data(#"{"total":{"val":"unknown"}}"#.utf8))) { XCTAssertEqual($0 as? ProviderError, .parse) }
        XCTAssertThrowsError(try XAIBillingParser.invoice(from: Data(#"{"coreInvoice":{"amountAfterVat":{"val":"unknown"}}}"#.utf8))) { XCTAssertEqual($0 as? ProviderError, .parse) }
        XCTAssertThrowsError(try XAIBillingParser.invoice(from: Data(#"{"coreInvoice":{"amountAfterVat":{"val":"unknown"},"amountBeforeVat":"30000","vatCost":"1250"}}"#.utf8))) { XCTAssertEqual($0 as? ProviderError, .parse) }
        let untaxed = try XAIBillingParser.invoice(from: Data(#"{"coreInvoice":{"amountBeforeVat":"30000"}}"#.utf8))
        XCTAssertEqual(untaxed.spend, 300, accuracy: 0.001)
        XCTAssertEqual(try XAIBillingParser.prepaidCredits(from: Data(#"{"total":{"val":"0"}}"#.utf8)), 0)
        XCTAssertEqual(try XAIBillingParser.invoice(from: Data(#"{"coreInvoice":{"amountAfterVat":{"val":0}}}"#.utf8)).spend, 0)
    }

    func testMoreCostPagesWithoutACursorAreNotATotal() throws {
        for body in [#"{"has_more":true,"data":[]}"#, #"{"has_more":true,"next_page":null,"data":[]}"#, #"{"has_more":true,"next_page":"","data":[]}"#] {
            XCTAssertThrowsError(try OpenAICostsParser.page(from: Data(body.utf8)), body) { XCTAssertEqual($0 as? ProviderError, .parse) }
            XCTAssertThrowsError(try AnthropicCostParser.page(from: Data(body.utf8)), body) { XCTAssertEqual($0 as? ProviderError, .parse) }
        }
    }

    func testMalformedPagingFlagsAndNonFiniteAmountsAreNotATotal() throws {
        for body in [#"{"has_more":"true","next_page":"p2","data":[]}"#, #"{"has_more":1,"next_page":"p2","data":[]}"#, #"{"next_page":"p2","data":[]}"#, #"{"has_more":null,"next_page":"p2","data":[]}"#] {
            XCTAssertThrowsError(try OpenAICostsParser.page(from: Data(body.utf8)), body) { XCTAssertEqual($0 as? ProviderError, .parse) }
            XCTAssertThrowsError(try AnthropicCostParser.page(from: Data(body.utf8)), body) { XCTAssertEqual($0 as? ProviderError, .parse) }
        }
        XCTAssertNil(try OpenAICostsParser.page(from: Data(#"{"has_more":false,"data":[]}"#.utf8)).nextPage)
        XCTAssertThrowsError(try OpenAICostsParser.page(from: Data(#"{"data":[{"results":[{"amount":{"value":"NaN"}}]}]}"#.utf8)))
        XCTAssertThrowsError(try AnthropicCostParser.page(from: Data(#"{"data":[{"results":[{"amount":"Infinity"}]}]}"#.utf8)))
    }

    func testXAITeamCreditsAndInvoice() throws {
        XCTAssertEqual(try XAIBillingParser.teamID(fromValidation: fixture("xai-validation")), "team-placeholder", "scopeId wins over the deprecated teamId")
        XCTAssertFalse(XAIBillingParser.canWrite(fromValidation: fixture("xai-validation")))
        XCTAssertTrue(XAIBillingParser.canWrite(fromValidation: Data(#"{"scopeId":"t","acls":["api-key:endpoint:*"]}"#.utf8)))

        let invoice = try XAIBillingParser.invoice(from: fixture("xai-invoice-preview"))
        XCTAssertEqual(invoice.spend, 312.5, accuracy: 0.001)
        XCTAssertEqual(invoice.limit ?? 0, 1000, accuracy: 0.001)
        XCTAssertEqual(try XAIBillingParser.prepaidCredits(from: fixture("xai-prepaid-balance")), 25, accuracy: 0.001)

        let window = OrgSpend.spendWindow(invoice.spend, limit: invoice.limit, now: now)
        XCTAssertTrue(window.isMetered)
        XCTAssertEqual(window.usedPercent, 31.25, accuracy: 0.001)
        XCTAssertEqual(window.resetsAt, Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 10, day: 1)))
    }

    func testAnOverspentXAILedgerHasNoCreditsLeft() throws {
        XCTAssertEqual(try XAIBillingParser.prepaidCredits(from: Data(#"{"total":{"val":"500"}}"#.utf8)), 0)
        XCTAssertEqual(try XAIBillingParser.prepaidCredits(from: Data(#"{"total":{"val":"-1250"}}"#.utf8)), 12.5, accuracy: 0.001)
    }

    func testXAIInvoiceFailuresAreNotAPrepaidOnlyTeam() async throws {
        defer {
            TokenroomHTTP.overrideSession(nil)
            StubURLProtocol.reset()
        }
        func answer(invoice: Int, prepaid: Int = 200, headers: [String: String] = [:]) async -> Result<QuotaSnapshot, ProviderError> {
            StubURLProtocol.reset()
            StubURLProtocol.headers = headers
            let validation = fixture("xai-validation"), balance = fixture("xai-prepaid-balance"), preview = fixture("xai-invoice-preview")
            StubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.hasSuffix("/validation") { return (200, validation) }
                if path.hasSuffix("/prepaid/balance") { return (prepaid, prepaid == 200 ? balance : Data()) }
                return (invoice, invoice == 200 ? preview : Data())
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubURLProtocol.self]
            TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
            do {
                return .success(try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "placeholder", now: now))
            } catch {
                return .failure(error as? ProviderError ?? .parse)
            }
        }

        guard case .failure(.rateLimited(let until)) = await answer(invoice: 429, headers: ["Retry-After": "120"]) else { return XCTFail("A 429 is a wait") }
        XCTAssertNotNil(until)
        let down = await answer(invoice: 503)
        XCTAssertEqual(down, .failure(.unreachable))
        guard case .failure(.expired) = await answer(invoice: 403) else { return XCTFail("A refused key") }

        let prepaidOnly = try await answer(invoice: 404).get()
        XCTAssertEqual(prepaidOnly.windows.map(\.id), ["balance"])
        XCTAssertEqual(prepaidOnly.windows.first?.amount?.remaining ?? 0, 25, accuracy: 0.001)
        guard case .failure(.rateLimited) = await answer(invoice: 404, prepaid: 429) else { return XCTFail("The credits' own 429 is kept") }

        let spend = try await answer(invoice: 200).get()
        XCTAssertEqual(spend.windows.map(\.id), ["spend-month"])
        XCTAssertEqual(spend.extra?.amount.remaining ?? 0, 25, accuracy: 0.001)
        let withoutCredits = try await answer(invoice: 200, prepaid: 503).get()
        XCTAssertEqual(withoutCredits.windows.map(\.id), ["spend-month"], "Credits that couldn't be read don't hide the spend")
        XCTAssertNil(withoutCredits.extra)
        guard case .failure(.rateLimited) = await answer(invoice: 200, prepaid: 429) else { return XCTFail("A 429 holds for the whole check") }
    }

    func testSpendWithoutLimitIsAnAmount() {
        let window = OrgSpend.spendWindow(312.5, now: now)
        XCTAssertFalse(window.isMetered)
        XCTAssertEqual(ReadingText.amountHeadline(window.amount!)?.hasSuffix("spent"), true)
    }

    func testBudgetTurnsSpendAndBalancesIntoMeters() throws {
        let spend = OrgSpend.snapshot(.openaiOrg, window: OrgSpend.spendWindow(250, now: now), fetchedAt: now)
        let budgeted = spend.applyingBudget(1000)
        XCTAssertTrue(budgeted.windows[0].isMetered)
        XCTAssertEqual(budgeted.usedPercent, 25, accuracy: 0.001)
        XCTAssertEqual(budgeted.windows[0].amount?.limit, 1000)

        let balance = try DeepSeekParser.snapshot(from: fixture("deepseek-balance"))
        let reference = balance.applyingBudget(50)
        XCTAssertEqual(reference.windows[0].usedPercent, 75.2, accuracy: 0.001, "$12.40 left of $50 is 75.2% used")

        let credits = try VercelGatewayParser.snapshot(from: fixture("vercel-credits"))
        XCTAssertEqual(credits.applyingBudget(100).usedPercent, 4.5, accuracy: 0.001, "Balances measure what's left, not lifetime use")
    }

    func testABudgetIsInTheFirstBalancesCurrency() throws {
        let balance = try DeepSeekParser.snapshot(from: fixture("deepseek-balance"))
        XCTAssertEqual(balance.budgetUnit, "usd")
        XCTAssertEqual(balance.budgetCurrencyCode, "USD")
        let budgeted = balance.applyingBudget(50)
        let dollars = budgeted.windows[0]
        XCTAssertTrue(dollars.isMetered)
        XCTAssertEqual(dollars.amount?.used ?? 0, 37.6, accuracy: 0.001, "Spent from the $50 reference, not a lifetime total")
        XCTAssertEqual(dollars.amount?.limit, 50)
        XCTAssertEqual(dollars.amount?.remaining, 12.4)
        XCTAssertEqual(ReadingText.amountDetail(try XCTUnwrap(dollars.amount)), "\(AmountFormat.text(37.6, unit: "usd")) of \(AmountFormat.text(50, unit: "usd"))")
        XCTAssertEqual(budgeted.windows[1], balance.windows[1], "A yuan balance isn't measured against a dollar budget")

        let china = try MoonshotParser.snapshot(from: fixture("moonshot-balance"), region: "China")
        XCTAssertEqual(china.budgetCurrencyCode, "CNY")
        let reference = china.applyingBudget(100)
        XCTAssertEqual(reference.usedPercent, 100 - 49.58894, accuracy: 0.001)
        XCTAssertEqual(reference.windows[0].amount?.unit, "cny")
        XCTAssertEqual(reference.windows[0].amount?.used ?? 0, 100 - 49.58894, accuracy: 0.001)

        let spend = OrgSpend.snapshot(.openaiOrg, window: OrgSpend.spendWindow(250, now: now), fetchedAt: now)
        XCTAssertEqual(spend.budgetCurrencyCode, "USD")
        XCTAssertEqual(spend.applyingBudget(1000).windows[0].amount?.used, 250, "Spend keeps what was spent")
        let plain = QuotaSnapshot(provider: .claude, usedPercent: 0, resetsAt: nil, fetchedAt: now, primaryTitle: "Weekly", windows: [])
        XCTAssertNil(plain.budgetUnit)
        XCTAssertEqual(plain.budgetCurrencyCode, "USD")
    }

    func testAmountsSayWhatIsLeftOrSpent() {
        XCTAssertEqual(ReadingText.amountHeadline(QuotaAmount(remaining: 12.4, unit: "usd")), "\(AmountFormat.text(12.4, unit: "usd")) left")
        XCTAssertEqual(ReadingText.amountHeadline(QuotaAmount(used: 37.6, limit: 50, unit: "usd")), "\(AmountFormat.text(12.4, unit: "usd")) left", "Worked out from a limit")
        XCTAssertEqual(ReadingText.amountHeadline(QuotaAmount(remaining: 80, unit: "cny")), "\(AmountFormat.text(80, unit: "cny")) left")
        XCTAssertEqual(ReadingText.amountHeadline(QuotaAmount(used: 312.5, unit: "usd")), "\(AmountFormat.text(312.5, unit: "usd")) spent")
        XCTAssertNil(ReadingText.amountHeadline(QuotaAmount(unit: "usd")))
    }

    func testASavedReadingTakesANewBudget() throws {
        let balance = try DeepSeekParser.snapshot(from: fixture("deepseek-balance"))
        let saved = RelayProvider(provider: .deepseek, status: .live(balance.applyingBudget(50)), checkedAt: now)
        let rebudgeted = saved.applyingBudget(100)
        XCTAssertEqual(rebudgeted.windows[0].used, 87.6, accuracy: 0.001, "$12.40 left of $100")
        XCTAssertEqual(rebudgeted.windows[0].amount?.limit, 100)
        XCTAssertEqual(rebudgeted, RelayProvider(provider: .deepseek, status: .live(balance.applyingBudget(100)), checkedAt: now), "As if read with it")
        XCTAssertEqual(saved.applyingBudget(50), saved, "The same budget changes nothing")

        let cleared = saved.applyingBudget(nil).windows[0]
        XCTAssertFalse(cleared.isMetered, "No reference: the balance again")
        XCTAssertEqual(cleared.amount?.remaining, 12.4)
        XCTAssertNil(cleared.amount?.limit)

        let spend = OrgSpend.snapshot(.anthropicOrg, window: OrgSpend.spendWindow(250, now: now), fetchedAt: now)
        let savedSpend = RelayProvider(provider: .anthropicOrg, status: .live(spend.applyingBudget(1000)), checkedAt: now)
        XCTAssertEqual(savedSpend.applyingBudget(500).windows[0].used, 50, accuracy: 0.001)
        XCTAssertEqual(savedSpend.applyingBudget(500).windows[0].amount?.used, 250, "Spend keeps what was spent")

        let limited = try OpenRouterParser.snapshot(from: fixture("openrouter-limited"), fetchedAt: now)
        let own = RelayProvider(provider: .openrouter, status: .live(limited), checkedAt: now)
        XCTAssertEqual(own.applyingBudget(10), own, "A provider's own limit stays")
    }

    func testBudgetLeavesMeteredWindowsAndMissingBudgetsAlone() throws {
        let metered = try OpenRouterParser.snapshot(from: fixture("openrouter-limited"), fetchedAt: now)
        XCTAssertEqual(metered.applyingBudget(10), metered)
        let spend = OrgSpend.snapshot(.anthropicOrg, window: OrgSpend.spendWindow(250, now: now), fetchedAt: now)
        XCTAssertEqual(spend.applyingBudget(nil), spend)
        XCTAssertEqual(spend.applyingBudget(0), spend)
    }

    @MainActor
    func testChangingABudgetUpdatesTheReadingAtOnce() async throws {
        let suite = "tokenroom.tests.\(Self.self)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(["openaiOrg"], forKey: "enabledProviders")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let snapshot = OrgSpend.snapshot(.openaiOrg, window: OrgSpend.spendWindow(250, now: now), fetchedAt: now)
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [FixedClient(provider: .openaiOrg, snapshot: snapshot)],
            cache: SnapshotCache(directory: folder)
        )
        await store.refresh(force: true)
        XCTAssertTrue(store.menuMeters.isEmpty, "Spend without a budget stays out of the menu bar")

        store.settings.setBudget(500, for: .openaiOrg)
        store.budgetDidChange(for: .openaiOrg)
        XCTAssertEqual(store.statuses[.openaiOrg]?.snapshot?.usedPercent ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(store.menuMeters.map(\.provider), [.openaiOrg])
        XCTAssertEqual(AppSettings(defaults: defaults).budget(for: .openaiOrg), 500, "Budgets persist")
    }
}

private struct FixedClient: ProviderClient {
    let provider: Provider
    let snapshot: QuotaSnapshot
    func fetch() async -> Result<QuotaSnapshot, ProviderError> { .success(snapshot) }
}
