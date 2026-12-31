import Synchronization
import XCTest
@testable import Tokenroom

final class ProviderWireOptimizationTests: XCTestCase {
    private let calendar = Calendar.gregorianUTC
    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
    private var folders: [URL] = []
    private var suites: [String] = []

    override func setUp() {
        super.setUp()
        resetAllCaches()
    }

    override func tearDown() {
        resetAllCaches()
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        suites.forEach(TestDefaults.remove)
        suites = []
        super.tearDown()
    }

    private func resetAllCaches() {
        TokenroomHTTP.overrideSession(nil)
        TokenroomHTTP.resetConditionalCache()
        OrgSpend.resetCache()
        APIKeyClient.resetMiniMaxEndpointCache()
        APIKeyClient.resetCopilotLoginCache()
        CopilotClient.resetFallbackCache()
        CopilotCredentials.invalidate()
        DevinClient.resetRefusedCredentials()
        GrokClient.resetPlanCache()
        OpenAIClient.resetExpiryCache()
        WireStubURLProtocol.reset()
    }

    private func fixture(_ name: String) -> Data {
        try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json"))
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func makeDefaults() -> UserDefaults {
        let name = "tokenroom.tests.wire.\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func installStub(_ handler: @escaping @Sendable (URLRequest, Data) -> WireStubResponse) {
        WireStubURLProtocol.reset()
        WireStubURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WireStubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
    }

    private func queryValue(_ name: String, in request: URLRequest) -> String? {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?.first { $0.name == name }?.value
    }

    private func openAIDailyJSON(days: [(day: Int, amount: Double)], year: Int = 2026, month: Int = 9, nextPage: String? = nil) -> Data {
        let buckets: [[String: Any]] = days.map { entry in
            let start = Int(utc(year, month, entry.day).timeIntervalSince1970)
            return [
                "object": "bucket",
                "start_time": start,
                "end_time": start + 86_400,
                "results": [
                    [
                        "object": "organization.costs.result",
                        "amount": ["value": entry.amount, "currency": "usd"],
                        "line_item": "gpt-5-input-tokens",
                        "project_id": "proj_placeholder_\(entry.day)",
                    ]
                ],
            ]
        }
        var root: [String: Any] = ["object": "page", "has_more": nextPage != nil, "data": buckets]
        if let nextPage { root["next_page"] = nextPage } else { root["next_page"] = NSNull() }
        return try! JSONSerialization.data(withJSONObject: root)
    }

    private func anthropicDailyJSON(days: [(day: Int, cents: Double)], year: Int = 2026, month: Int = 9, nextPage: String? = nil) -> Data {
        let formatter = ISO8601DateFormatter()
        let buckets: [[String: Any]] = days.map { entry in
            let start = utc(year, month, entry.day)
            let end = start.addingTimeInterval(86_400)
            return [
                "starting_at": formatter.string(from: start),
                "ending_at": formatter.string(from: end),
                "results": [
                    [
                        "currency": "USD",
                        "amount": String(entry.cents),
                        "workspace_id": "wrkspc_placeholder_\(entry.day)",
                        "cost_type": "tokens",
                    ]
                ],
            ]
        }
        var root: [String: Any] = ["has_more": nextPage != nil, "data": buckets]
        if let nextPage { root["next_page"] = nextPage } else { root["next_page"] = NSNull() }
        return try! JSONSerialization.data(withJSONObject: root)
    }


    func testOpenAIOrgCachesClosedDaysAndQueriesTwoDayTailOnSubsequentPolls() async throws {
        let page1 = openAIDailyJSON(days: (1...12).map { ($0, 1.0) }, nextPage: "p2")
        let page2 = openAIDailyJSON(days: (13...23).map { ($0, 2.0) }, nextPage: "p3")
        let page3 = openAIDailyJSON(days: [(24, 5.0), (25, 3.0)])
        let updatedTail = openAIDailyJSON(days: [(24, 5.5), (25, 4.25)])
        let octFull = openAIDailyJSON(days: [(1, 7.0), (2, 2.5)], month: 10)
        let sep24Epoch = String(Int(utc(2026, 9, 24).timeIntervalSince1970))
        let sep01Epoch = String(Int(utc(2026, 9, 1).timeIntervalSince1970))
        let oct01Epoch = String(Int(utc(2026, 10, 1).timeIntervalSince1970))

        installStub { request, body in
            let start = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?.first { $0.name == "start_time" }?.value
            let page = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?.first { $0.name == "page" }?.value
            if start == oct01Epoch { return WireStubResponse(status: 200, body: octFull) }
            if start == sep24Epoch { return WireStubResponse(status: 200, body: updatedTail) }
            if page == "p2" { return WireStubResponse(status: 200, body: page2) }
            if page == "p3" { return WireStubResponse(status: 200, body: page3) }
            return WireStubResponse(status: 200, body: page1)
        }

        let first = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-key-a", now: now)
        XCTAssertEqual(first.windows.first?.amount?.used ?? 0, 42.0, accuracy: 0.0001)
        XCTAssertEqual(WireStubURLProtocol.records.count, 3)
        XCTAssertEqual(queryValue("start_time", in: WireStubURLProtocol.records[0].request), sep01Epoch)

        let beforePoll2 = WireStubURLProtocol.records.count
        let second = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-key-a", now: now.addingTimeInterval(15 * 60))
        XCTAssertEqual(second.windows.first?.amount?.used ?? 0, 43.75, accuracy: 0.0001)
        XCTAssertEqual(WireStubURLProtocol.records.count - beforePoll2, 1, "Second poll fetches only 1 tail page")
        XCTAssertEqual(queryValue("start_time", in: WireStubURLProtocol.records.last!.request), sep24Epoch)

        let beforeKeyB = WireStubURLProtocol.records.count
        let keyB = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-key-b", now: now.addingTimeInterval(16 * 60))
        XCTAssertEqual(keyB.windows.first?.amount?.used ?? 0, 42.0, accuracy: 0.0001)
        XCTAssertEqual(WireStubURLProtocol.records.count - beforeKeyB, 3)
        XCTAssertEqual(queryValue("start_time", in: WireStubURLProtocol.records[beforeKeyB].request), sep01Epoch)

        let beforeOct = WireStubURLProtocol.records.count
        let oct = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-key-a", now: utc(2026, 10, 2, hour: 8))
        XCTAssertEqual(oct.windows.first?.amount?.used ?? 0, 9.5, accuracy: 0.0001)
        XCTAssertEqual(WireStubURLProtocol.records.count - beforeOct, 1)
        XCTAssertEqual(queryValue("start_time", in: WireStubURLProtocol.records.last!.request), oct01Epoch)
    }

    func testAnthropicOrgCachesClosedDaysAndReconcilesAfter24Hours() async throws {
        let full = anthropicDailyJSON(days: (1...23).map { ($0, 100.0) } + [(24, 250.0), (25, 150.0)])
        let tail = anthropicDailyJSON(days: [(24, 300.0), (25, 400.0)])
        let sep24ISO = "2026-09-24T00:00:00Z"
        let sep01ISO = "2026-09-01T00:00:00Z"

        installStub { request, _ in
            let start = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?.first { $0.name == "starting_at" }?.value
            return WireStubResponse(status: 200, body: start == sep24ISO ? tail : full)
        }

        let first = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "sk-ant-admin-a", now: now)
        XCTAssertEqual(first.windows.first?.amount?.used ?? 0, 27.0, accuracy: 0.0001)
        XCTAssertEqual(queryValue("starting_at", in: WireStubURLProtocol.records[0].request), sep01ISO)

        let second = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "sk-ant-admin-a", now: now.addingTimeInterval(20 * 60))
        XCTAssertEqual(second.windows.first?.amount?.used ?? 0, 30.0, accuracy: 0.0001)
        XCTAssertEqual(queryValue("starting_at", in: WireStubURLProtocol.records[1].request), sep24ISO)

        let reconciled = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "sk-ant-admin-a", now: now.addingTimeInterval(24 * 3600 + 60))
        XCTAssertEqual(reconciled.windows.first?.amount?.used ?? 0, 27.0, accuracy: 0.0001)
        XCTAssertEqual(queryValue("starting_at", in: WireStubURLProtocol.records[2].request), sep01ISO)
    }

    func testOrgSpendFiltersNextMonthBuckets() async throws {
        let sepDays: [[String: Any]] = [
            [
                "object": "bucket",
                "start_time": Int(utc(2026, 9, 10).timeIntervalSince1970),
                "end_time": Int(utc(2026, 9, 11).timeIntervalSince1970),
                "results": [["amount": ["value": 24.0, "currency": "usd"]]],
            ],
            [
                "object": "bucket",
                "start_time": Int(utc(2026, 9, 30).timeIntervalSince1970),
                "end_time": Int(utc(2026, 10, 1).timeIntervalSince1970),
                "results": [["amount": ["value": 2.0, "currency": "usd"]]],
            ],
            [
                "object": "bucket",
                "start_time": Int(utc(2026, 10, 1).timeIntervalSince1970),
                "end_time": Int(utc(2026, 10, 2).timeIntervalSince1970),
                "results": [["amount": ["value": 99.0, "currency": "usd"]]],
            ],
        ]
        let openAIBody = try JSONSerialization.data(withJSONObject: ["object": "page", "has_more": false, "data": sepDays])
        let anthropicCrossMonth = try JSONSerialization.data(withJSONObject: [
            "has_more": false,
            "data": [
                ["starting_at": "2026-09-10T00:00:00Z", "ending_at": "2026-09-11T00:00:00Z", "results": [["amount": "1000", "currency": "USD"]]],
                ["starting_at": "2026-09-30T00:00:00Z", "ending_at": "2026-10-01T00:00:00Z", "results": [["amount": "500", "currency": "USD"]]],
                ["starting_at": "2026-10-01T00:00:00Z", "ending_at": "2026-10-02T00:00:00Z", "results": [["amount": "9000", "currency": "USD"]]],
            ],
        ])

        installStub { request, _ in
            if request.url?.host == "api.anthropic.com" {
                return WireStubResponse(status: 200, body: anthropicCrossMonth)
            }
            return WireStubResponse(status: 200, body: openAIBody)
        }

        let endOfSep = utc(2026, 9, 30, hour: 23)
        let openAI = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-boundary", now: endOfSep)
        XCTAssertEqual(openAI.windows.first?.amount?.used ?? 0, 26.0, accuracy: 0.0001, "OpenAI excludes Oct 1 bucket on uncached read")
        let openAITail = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-boundary", now: endOfSep.addingTimeInterval(600))
        XCTAssertEqual(openAITail.windows.first?.amount?.used ?? 0, 26.0, accuracy: 0.0001, "OpenAI excludes Oct 1 bucket on cached tail read")

        let anthropic = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "sk-ant-admin-boundary", now: endOfSep)
        XCTAssertEqual(anthropic.windows.first?.amount?.used ?? 0, 15.0, accuracy: 0.0001, "Anthropic excludes Oct 1 bucket on uncached read")
        let anthropicTail = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "sk-ant-admin-boundary", now: endOfSep.addingTimeInterval(600))
        XCTAssertEqual(anthropicTail.windows.first?.amount?.used ?? 0, 15.0, accuracy: 0.0001, "Anthropic excludes Oct 1 bucket on cached tail read")
    }

    func testProviderMinimumIntervalsAndKeyFetchGateDeduplication() {
        XCTAssertEqual(Provider.openaiOrg.minimumInterval, 15 * 60)
        XCTAssertEqual(Provider.anthropicOrg.minimumInterval, 15 * 60)
        XCTAssertEqual(Provider.xaiOrg.minimumInterval, 15 * 60)

        for provider in [Provider.copilot, .zai, .minimax, .kimiCode, .opencodeGo, .deepseek, .moonshot, .vercelGateway] {
            XCTAssertEqual(provider.minimumInterval, 5 * 60, "\(provider) should have 5-minute spacing")
        }

        let defaults = makeDefaults()
        let appGate = KeyFetchGate(defaults: defaults, lockDirectory: nil)
        let widgetGate = KeyFetchGate(defaults: defaults, lockDirectory: nil)

        appGate.recordAttempt(.openaiOrg, at: now)
        XCTAssertTrue(widgetGate.isResting(.openaiOrg, now: now.addingTimeInterval(14 * 60)))
        XCTAssertFalse(widgetGate.isResting(.openaiOrg, now: now.addingTimeInterval(15 * 60)))

        appGate.recordAttempt(.deepseek, at: now)
        XCTAssertTrue(widgetGate.isResting(.deepseek, now: now.addingTimeInterval(4 * 60)))
        XCTAssertFalse(widgetGate.isResting(.deepseek, now: now.addingTimeInterval(5 * 60)))
    }


    func testXAIOrgCachesTeamIDAnd404LegsAndUsesSingleValidationInCheck() async throws {
        let validation = Data(#"{"scopeId":"team-placeholder","acls":["billing:read","api-key:write"]}"#.utf8)
        let prepaid = fixture("xai-prepaid-balance")
        let invoice = fixture("xai-invoice-preview")
        let mode = Mutex("prepaid-only")

        installStub { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/management-keys/validation") { return WireStubResponse(status: 200, body: validation) }
            switch mode.withLock({ $0 }) {
            case "prepaid-only":
                if path.hasSuffix("/prepaid/balance") { return WireStubResponse(status: 200, body: prepaid) }
                return WireStubResponse(status: 404, body: Data())
            case "postpaid-only":
                if path.hasSuffix("/prepaid/balance") { return WireStubResponse(status: 404, body: Data()) }
                return WireStubResponse(status: 200, body: invoice)
            case "invoice-503":
                if path.hasSuffix("/prepaid/balance") { return WireStubResponse(status: 200, body: prepaid) }
                return WireStubResponse(status: 503, body: Data())
            default:
                return WireStubResponse(status: 404, body: Data())
            }
        }

        let checked = try await APIKeyClient.check(for: .xaiOrg, key: "xai-key-prepaid", region: nil)
        XCTAssertNotNil(checked.warning)
        XCTAssertEqual(checked.snapshot.windows.map(\.id), ["balance"])
        let validationCallsInCheck = WireStubURLProtocol.records.filter { $0.request.url?.path.hasSuffix("/validation") == true }.count
        XCTAssertEqual(validationCallsInCheck, 1, "check() must reuse its single validation call")

        let beforePoll2 = WireStubURLProtocol.records.count
        let poll2 = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-key-prepaid", now: Date().addingTimeInterval(60))
        XCTAssertEqual(poll2.windows.map(\.id), ["balance"])
        let poll2Paths = WireStubURLProtocol.records.dropFirst(beforePoll2).compactMap { $0.request.url?.path }
        XCTAssertEqual(poll2Paths.count, 2)
        XCTAssertEqual(Set(poll2Paths), [
            "/v1/billing/teams/team-placeholder/prepaid/balance",
            "/v1/billing/teams/team-placeholder/postpaid/invoice/preview",
        ])

        mode.withLock { $0 = "invoice-503" }
        do {
            _ = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-key-prepaid", now: Date().addingTimeInterval(120))
            XCTFail("503 on invoice preview after prior 404 must still fail")
        } catch {
            XCTAssertEqual(error as? ProviderError, .unreachable)
        }

        mode.withLock { $0 = "postpaid-only" }
        let post1 = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-key-postpaid", now: now)
        XCTAssertEqual(post1.windows.map(\.id), ["spend-month"])
        let beforePost2 = WireStubURLProtocol.records.count
        let post2 = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-key-postpaid", now: now.addingTimeInterval(15 * 60))
        XCTAssertEqual(post2.windows.map(\.id), ["spend-month"])
        let post2Paths = WireStubURLProtocol.records.dropFirst(beforePost2).compactMap { $0.request.url?.path }
        XCTAssertEqual(post2Paths, ["/v1/billing/teams/team-placeholder/postpaid/invoice/preview"])

        mode.withLock { $0 = "invoice-503" }
        for attempt in 1...2 {
            do {
                _ = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-key-failing", now: now.addingTimeInterval(Double(attempt * 60)))
                XCTFail("503 on invoice preview must never fall back to prepaid credits")
            } catch {
                XCTAssertEqual(error as? ProviderError, .unreachable)
            }
        }
    }

    func testXAIOrgFetchesPrepaidAndInvoiceConcurrently() async throws {
        let validation = fixture("xai-validation")
        let prepaid = fixture("xai-prepaid-balance")
        let invoice = fixture("xai-invoice-preview")
        let prepaidArrived = DispatchSemaphore(value: 0)
        let invoiceArrived = DispatchSemaphore(value: 0)
        let inFlight = Mutex((current: 0, max: 0))

        installStub { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/validation") { return WireStubResponse(status: 200, body: validation) }
            inFlight.withLock { state in
                state.current += 1
                state.max = max(state.max, state.current)
            }
            defer { inFlight.withLock { $0.current -= 1 } }
            if path.hasSuffix("/prepaid/balance") {
                prepaidArrived.signal()
                _ = invoiceArrived.wait(timeout: .now() + 0.5)
                return WireStubResponse(status: 200, body: prepaid)
            }
            invoiceArrived.signal()
            _ = prepaidArrived.wait(timeout: .now() + 0.5)
            return WireStubResponse(status: 200, body: invoice)
        }

        let snapshot = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-key-concurrent", now: now)
        XCTAssertEqual(inFlight.withLock { $0.max }, 2, "prepaid/balance and postpaid/invoice/preview must run concurrently")
        XCTAssertEqual(snapshot.windows.map(\.id), ["spend-month"])
        XCTAssertEqual(snapshot.extra?.amount.remaining ?? 0, 25, accuracy: 0.001)
    }


    func testCopilotCachesLoginAndUsesConditional304WithZeroBodyBytes() async throws {
        let userBody = Data(#"{"login":"octocat-placeholder","id":1,"type":"User"}"#.utf8)
        let usageBody = fixture("copilot-ai-credit-usage")
        let etag = "\"copilot-billing-v1\""
        let authStatus = Mutex(200)

        installStub { request, _ in
            let status = authStatus.withLock { $0 }
            if status != 200 { return WireStubResponse(status: status, body: Data()) }
            if request.url?.path == "/user" {
                return WireStubResponse(status: 200, body: userBody, headers: ["ETag": "\"user-v1\""])
            }
            if request.value(forHTTPHeaderField: "If-None-Match") == etag {
                return WireStubResponse(status: 304, body: Data(), headers: ["ETag": etag])
            }
            return WireStubResponse(status: 200, body: usageBody, headers: ["ETag": etag])
        }

        let first = try await APIKeyClient.copilotSnapshot(key: "github_pat_placeholder_1", planName: "Pro+", now: now)
        XCTAssertEqual(first.windows.first?.amount?.used ?? 0, 600.5, accuracy: 0.0001)
        XCTAssertEqual(WireStubURLProtocol.records.map { $0.request.url?.path }, [
            "/user",
            "/users/octocat-placeholder/settings/billing/ai_credit/usage",
        ])

        let beforePoll2 = WireStubURLProtocol.records.count
        let second = try await APIKeyClient.copilotSnapshot(key: "github_pat_placeholder_1", planName: "Pro+", now: now.addingTimeInterval(10 * 60))
        XCTAssertEqual(second.windows.first?.amount?.used ?? 0, 600.5, accuracy: 0.0001)
        let poll2Records = Array(WireStubURLProtocol.records.dropFirst(beforePoll2))
        XCTAssertEqual(poll2Records.map { $0.request.url?.path }, ["/users/octocat-placeholder/settings/billing/ai_credit/usage"])
        XCTAssertEqual(poll2Records[0].request.value(forHTTPHeaderField: "If-None-Match"), etag)
        XCTAssertEqual(poll2Records[0].responseStatus, 304)
        XCTAssertEqual(poll2Records[0].responseBodyBytes, 0)

        let beforeKey2 = WireStubURLProtocol.records.count
        _ = try await APIKeyClient.copilotSnapshot(key: "github_pat_placeholder_2", planName: "Pro", now: now.addingTimeInterval(11 * 60))
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(beforeKey2).first?.request.url?.path, "/user")

        authStatus.withLock { $0 = 401 }
        do {
            _ = try await APIKeyClient.copilotSnapshot(key: "github_pat_placeholder_1", planName: "Pro+", now: now.addingTimeInterval(12 * 60))
            XCTFail("Expected 401 expired")
        } catch {
            XCTAssertEqual(error as? ProviderError, .expired(CopilotBilling.tokenExpiredHint))
        }
        authStatus.withLock { $0 = 200 }
        let beforeRecovery = WireStubURLProtocol.records.count
        _ = try await APIKeyClient.copilotSnapshot(key: "github_pat_placeholder_1", planName: "Pro+", now: now.addingTimeInterval(13 * 60))
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(beforeRecovery).first?.request.url?.path, "/user", "401 cleared cached login")
    }

    func testCopilotClientSkipsPermanentInternalFallbackWhenPATIsConfigured() async throws {
        let config = try makeFolder()
        let apps = config.appendingPathComponent("github-copilot/apps.json")
        try FileManager.default.createDirectory(at: apps.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"github.com:Iv1.placeholder":{"user":"octocat-placeholder","oauth_token":"placeholder-oauth-token"}}"#.utf8).write(to: apps)
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        try keys.save("github_pat_fallback", for: .copilot, region: "Pro")
        let previous = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        defer {
            if let previous { setenv("XDG_CONFIG_HOME", previous, 1) } else { unsetenv("XDG_CONFIG_HOME") }
            try? keys.remove(for: .copilot)
        }
        setenv("XDG_CONFIG_HOME", config.path, 1)
        CopilotCredentials.invalidate()

        let user = Data(#"{"login":"octocat-placeholder"}"#.utf8)
        let usage = fixture("copilot-ai-credit-usage")
        installStub { request, _ in
            switch request.url?.path {
            case "/copilot_internal/user": return WireStubResponse(status: 404, body: Data())
            case "/user": return WireStubResponse(status: 200, body: user)
            default: return WireStubResponse(status: 200, body: usage)
            }
        }

        let client = CopilotClient(keys: keys)
        let first = try await client.fetch().get()
        XCTAssertEqual(first.source, "copilot-token")
        XCTAssertEqual(WireStubURLProtocol.records.map { $0.request.url?.path }, [
            "/copilot_internal/user",
            "/user",
            "/users/octocat-placeholder/settings/billing/ai_credit/usage",
        ])

        let beforePoll2 = WireStubURLProtocol.records.count
        let second = try await client.fetch().get()
        XCTAssertEqual(second.source, "copilot-token")
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(beforePoll2).map { $0.request.url?.path }, [
            "/users/octocat-placeholder/settings/billing/ai_credit/usage",
        ])
    }

    func testCopilotInternal403RateLimitStaysRateLimitedWithoutInvalidatingLogin() async throws {
        let config = try makeFolder()
        let apps = config.appendingPathComponent("github-copilot/apps.json")
        try FileManager.default.createDirectory(at: apps.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"github.com:Iv1.placeholder":{"user":"octocat-placeholder","oauth_token":"placeholder-oauth-token"}}"#.utf8).write(to: apps)
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        try keys.save("github_pat_fallback", for: .copilot, region: "Pro")
        let previous = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        defer {
            if let previous { setenv("XDG_CONFIG_HOME", previous, 1) } else { unsetenv("XDG_CONFIG_HOME") }
            try? keys.remove(for: .copilot)
            CopilotCredentials.invalidate()
        }
        setenv("XDG_CONFIG_HOME", config.path, 1)
        CopilotCredentials.invalidate()

        let resetEpoch = Int(Date().addingTimeInterval(600).timeIntervalSince1970)
        installStub { request, _ in
            if request.url?.path == "/copilot_internal/user" {
                return WireStubResponse(
                    status: 403,
                    body: Data(#"{"message":"API rate limit exceeded"}"#.utf8),
                    headers: [
                        "X-RateLimit-Remaining": "0",
                        "X-RateLimit-Reset": String(resetEpoch),
                    ]
                )
            }
            XCTFail("Rate-limited internal endpoint must not fall back to PAT")
            return WireStubResponse(status: 500, body: Data())
        }

        let client = CopilotClient(keys: keys)
        let result = await client.fetch()
        guard case .failure(.rateLimited(let until)) = result else {
            return XCTFail("Expected rateLimited, got \(result)")
        }
        XCTAssertEqual(until?.timeIntervalSince1970 ?? 0, Double(resetEpoch), accuracy: 2)
        XCTAssertEqual(WireStubURLProtocol.records.map { $0.request.url?.path }, ["/copilot_internal/user"])
        try FileManager.default.removeItem(at: apps)
        XCTAssertEqual(CopilotCredentials.token(configDirectory: config), "placeholder-oauth-token", "403 rate limit must not invalidate cached login")
    }

    func testCopilotFallbackCacheSurvivesTransientPATErrors() async throws {
        let config = try makeFolder()
        let apps = config.appendingPathComponent("github-copilot/apps.json")
        try FileManager.default.createDirectory(at: apps.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"github.com:Iv1.placeholder":{"user":"octocat-placeholder","oauth_token":"placeholder-oauth-token"}}"#.utf8).write(to: apps)
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        try keys.save("github_pat_fallback", for: .copilot, region: "Pro")
        let previous = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        defer {
            if let previous { setenv("XDG_CONFIG_HOME", previous, 1) } else { unsetenv("XDG_CONFIG_HOME") }
            try? keys.remove(for: .copilot)
            CopilotCredentials.invalidate()
        }
        setenv("XDG_CONFIG_HOME", config.path, 1)
        CopilotCredentials.invalidate()

        let user = Data(#"{"login":"octocat-placeholder"}"#.utf8)
        let usage = fixture("copilot-ai-credit-usage")
        let usageStatus = Mutex(200)
        installStub { request, _ in
            switch request.url?.path {
            case "/copilot_internal/user": return WireStubResponse(status: 404, body: Data())
            case "/user": return WireStubResponse(status: 200, body: user)
            default:
                let status = usageStatus.withLock { $0 }
                return WireStubResponse(status: status, body: status == 200 ? usage : Data())
            }
        }

        let client = CopilotClient(keys: keys)
        _ = try await client.fetch().get()

        usageStatus.withLock { $0 = 503 }
        let before503 = WireStubURLProtocol.records.count
        let result503 = await client.fetch()
        XCTAssertEqual(result503, .failure(.unreachable))
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(before503).map { $0.request.url?.path }, [
            "/users/octocat-placeholder/settings/billing/ai_credit/usage",
        ])

        usageStatus.withLock { $0 = 429 }
        let before429 = WireStubURLProtocol.records.count
        let result429 = await client.fetch()
        guard case .failure(.rateLimited) = result429 else { return XCTFail("Expected rateLimited") }
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(before429).map { $0.request.url?.path }, [
            "/users/octocat-placeholder/settings/billing/ai_credit/usage",
        ])

        usageStatus.withLock { $0 = 200 }
        let beforeRecovery = WireStubURLProtocol.records.count
        _ = try await client.fetch().get()
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(beforeRecovery).map { $0.request.url?.path }, [
            "/users/octocat-placeholder/settings/billing/ai_credit/usage",
        ], "Transient PAT errors must not evict fallback cache")
    }

    func testMiniMaxRetainsCodingPlanCacheAndSkipsReprobeOnServerError() async throws {
        let legacy = fixture("minimax-coding-plan")
        let codingStatus = Mutex(200)
        installStub { request, _ in
            if request.url?.path.contains("token_plan") == true {
                return WireStubResponse(status: 404, body: Data())
            }
            let status = codingStatus.withLock { $0 }
            return WireStubResponse(status: status, body: status == 200 ? legacy : Data())
        }

        _ = try await APIKeyClient.minimaxSnapshot(key: "minimax-key-transient", region: nil, now: now)

        codingStatus.withLock { $0 = 503 }
        let before503 = WireStubURLProtocol.records.count
        do {
            _ = try await APIKeyClient.minimaxSnapshot(key: "minimax-key-transient", region: nil, now: now.addingTimeInterval(10 * 60))
            XCTFail("Expected unreachable")
        } catch {
            XCTAssertEqual(error as? ProviderError, .unreachable)
        }
        XCTAssertEqual(
            WireStubURLProtocol.records.dropFirst(before503).map { $0.request.url?.path },
            ["/v1/api/openplatform/coding_plan/remains"],
            "503 must not trigger redundant token_plan reprobe"
        )

        codingStatus.withLock { $0 = 200 }
        let beforeRecovery = WireStubURLProtocol.records.count
        _ = try await APIKeyClient.minimaxSnapshot(key: "minimax-key-transient", region: nil, now: now.addingTimeInterval(20 * 60))
        XCTAssertEqual(
            WireStubURLProtocol.records.dropFirst(beforeRecovery).map { $0.request.url?.path },
            ["/v1/api/openplatform/coding_plan/remains"],
            "503 must not evict cached Coding Plan preference"
        )
    }


    func testConditionalGETIsolatesTokensAndPreservesKimiAndPrivacyInvariants() async throws {
        let session = TokenroomHTTP.defaultSession
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertEqual(session.configuration.httpCookieAcceptPolicy, .never)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)

        let bodyA = Data(#"{"owner":"token-a","used":12}"#.utf8)
        let bodyB = Data(#"{"owner":"token-b","used":88}"#.utf8)
        let kimiBody = Data(#"{"usages":{}}"#.utf8)

        installStub { request, _ in
            if request.url?.host == "api.kimi.ai" {
                return WireStubResponse(status: 200, body: kimiBody, headers: ["ETag": "\"kimi-etag\""])
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer token-a" {
                if request.value(forHTTPHeaderField: "If-None-Match") == "\"etag-a\"" {
                    return WireStubResponse(status: 304, body: Data(), headers: ["ETag": "\"etag-a\"", "X-Refreshed": "yes"])
                }
                return WireStubResponse(status: 200, body: bodyA, headers: ["ETag": "\"etag-a\"", "Set-Cookie": "sid=secret"])
            }
            return WireStubResponse(status: 200, body: bodyB, headers: ["ETag": "\"etag-b\""])
        }

        let url = URL(string: "https://api.example.invalid/v1/quota")!
        let (firstA, respA1) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: "token-a"))
        XCTAssertEqual(firstA, bodyA)
        XCTAssertEqual(respA1.statusCode, 200)

        let (secondA, respA2) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: "token-a"))
        XCTAssertEqual(secondA, bodyA)
        XCTAssertEqual(respA2.statusCode, 200)
        XCTAssertEqual(respA2.value(forHTTPHeaderField: "X-Refreshed"), "yes")
        XCTAssertNil(respA2.value(forHTTPHeaderField: "Set-Cookie"))
        XCTAssertEqual(WireStubURLProtocol.records[1].request.value(forHTTPHeaderField: "If-None-Match"), "\"etag-a\"")
        XCTAssertEqual(WireStubURLProtocol.records[1].responseStatus, 304)

        let (firstB, respB1) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: "token-b"))
        XCTAssertEqual(firstB, bodyB)
        XCTAssertEqual(respB1.statusCode, 200)
        XCTAssertNil(WireStubURLProtocol.records[2].request.value(forHTTPHeaderField: "If-None-Match"))

        let kimiURL = CodingPlanEndpoint.kimiUsages(region: "Global")
        _ = try await TokenroomHTTP.data(for: TokenroomHTTP.request(kimiURL, token: "sk-kimi-placeholder"))
        _ = try await TokenroomHTTP.data(for: TokenroomHTTP.request(kimiURL, token: "sk-kimi-placeholder"))
        XCTAssertNil(WireStubURLProtocol.records.last?.request.value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertNil(WireStubURLProtocol.records.last?.request.value(forHTTPHeaderField: "If-Modified-Since"))
    }

    func testDelayed304DoesNotRestoreEntryEvictedByNoStore() async throws {
        let url = URL(string: "https://api.example.invalid/v1/race")!
        let bodyV1 = Data(#"{"v":1}"#.utf8)
        let bodyV2 = Data(#"{"v":2}"#.utf8)
        let bodyV3 = Data(#"{"v":3}"#.utf8)
        let callCount = Mutex(0)
        let delayed304Started = DispatchSemaphore(value: 0)
        let releaseDelayed304 = DispatchSemaphore(value: 0)
        defer { releaseDelayed304.signal() }
        let delayed304WaitResult = Mutex<DispatchTimeoutResult?>(nil)

        installStub { request, _ in
            let call = callCount.withLock { count -> Int in
                count += 1
                return count
            }
            if call == 1 {
                return WireStubResponse(status: 200, body: bodyV1, headers: ["ETag": "\"v1\""])
            }
            if call == 2 {
                delayed304Started.signal()
                let waitResult = releaseDelayed304.wait(timeout: .now() + 5)
                delayed304WaitResult.withLock { $0 = waitResult }
                return WireStubResponse(status: 304, body: Data(), headers: ["ETag": "\"v1\""])
            }
            if call == 3 {
                return WireStubResponse(status: 200, body: bodyV2, headers: ["Cache-Control": "no-store"])
            }
            return WireStubResponse(status: 200, body: bodyV3, headers: ["ETag": "\"v3\""])
        }

        let (first, _) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: "tok"))
        XCTAssertEqual(first, bodyV1)

        let delayedTask = Task {
            try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: "tok"))
        }
        XCTAssertEqual(delayed304Started.wait(timeout: .now() + 5), .success)

        let (evicted, _) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: "tok"))
        XCTAssertEqual(evicted, bodyV2)

        releaseDelayed304.signal()
        _ = try await delayedTask.value
        XCTAssertEqual(delayed304WaitResult.withLock { $0 }, .success, "Delayed 304 must wait until released after no-store eviction, not time out")

        let beforeFourth = WireStubURLProtocol.records.count
        let (fourth, _) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(url, token: "tok"))
        XCTAssertEqual(fourth, bodyV3)
        XCTAssertNil(WireStubURLProtocol.records[beforeFourth].request.value(forHTTPHeaderField: "If-None-Match"))
    }


    func testMiniMaxTriesEachMissingEndpointOnceAndEvictsCodingPlanHint() async throws {
        let legacy = fixture("minimax-coding-plan")
        let codingPath = "/v1/api/openplatform/coding_plan/remains"
        let tokenPath = "/v1/token_plan/remains"

        for (codingStatus, tokenStatus) in [(404, 404), (404, 405), (405, 404), (405, 405)] {
            let available = Mutex(true)
            installStub { request, _ in
                if request.url?.path == tokenPath {
                    return WireStubResponse(status: tokenStatus, body: Data())
                }
                return available.withLock { $0 }
                    ? WireStubResponse(status: 200, body: legacy)
                    : WireStubResponse(status: codingStatus, body: Data())
            }

            _ = try await APIKeyClient.minimaxSnapshot(key: "placeholder", region: nil, now: now)
            available.withLock { $0 = false }
            let before = WireStubURLProtocol.records.count
            do {
                _ = try await APIKeyClient.minimaxSnapshot(key: "placeholder", region: nil, now: now.addingTimeInterval(60))
                XCTFail("Expected both endpoints to be missing")
            } catch {
                XCTAssertEqual(error as? ProviderError, .unreachable)
            }
            let missing = WireStubURLProtocol.records.dropFirst(before)
            XCTAssertEqual(missing.map { $0.request.url?.path }, [codingPath, tokenPath], "Coding \(codingStatus), Token \(tokenStatus)")

            available.withLock { $0 = true }
            let recovery = WireStubURLProtocol.records.count
            let snapshot = try await APIKeyClient.minimaxSnapshot(key: "placeholder", region: nil, now: now.addingTimeInterval(120))
            XCTAssertEqual(snapshot.usedPercent, 75, accuracy: 0.001)
            XCTAssertEqual(WireStubURLProtocol.records.dropFirst(recovery).map { $0.request.url?.path }, [tokenPath, codingPath])
        }
    }

    func testMiniMaxRemembersCodingPlanFallbackAndReprobesOnError() async throws {
        let legacy = fixture("minimax-coding-plan")
        let tokenPlan = fixture("minimax-token-plan")
        let upgraded = Mutex(false)

        installStub { request, _ in
            let isTokenPlan = request.url?.path.contains("token_plan") == true
            if upgraded.withLock({ $0 }) {
                return isTokenPlan ? WireStubResponse(status: 200, body: tokenPlan) : WireStubResponse(status: 404, body: Data())
            }
            return isTokenPlan ? WireStubResponse(status: 404, body: Data()) : WireStubResponse(status: 200, body: legacy)
        }

        let first = try await APIKeyClient.minimaxSnapshot(key: "minimax-key-1", region: nil, now: now)
        XCTAssertEqual(first.usedPercent, 75, accuracy: 0.001)
        XCTAssertEqual(WireStubURLProtocol.records.map { $0.request.url?.path }, [
            "/v1/token_plan/remains",
            "/v1/api/openplatform/coding_plan/remains",
        ])

        let beforePoll2 = WireStubURLProtocol.records.count
        let second = try await APIKeyClient.minimaxSnapshot(key: "minimax-key-1", region: nil, now: now.addingTimeInterval(30 * 60))
        XCTAssertEqual(second.usedPercent, 75, accuracy: 0.001)
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(beforePoll2).map { $0.request.url?.path }, [
            "/v1/api/openplatform/coding_plan/remains",
        ])

        upgraded.withLock { $0 = true }
        let beforePoll3 = WireStubURLProtocol.records.count
        let third = try await APIKeyClient.minimaxSnapshot(key: "minimax-key-1", region: nil, now: now.addingTimeInterval(40 * 60))
        XCTAssertEqual(third.planLabel, "Token Plan Plus")
        XCTAssertEqual(WireStubURLProtocol.records.dropFirst(beforePoll3).map { $0.request.url?.path }, [
            "/v1/api/openplatform/coding_plan/remains",
            "/v1/token_plan/remains",
        ])
    }

    func testDevinSkipsPreviouslyRefusedCredentials() async throws {
        let validResponse = fixture("devin-user-status")
        installStub { _, body in
            let bodyText = String(decoding: body, as: UTF8.self)
            if bodyText.contains("revoked-key") {
                return WireStubResponse(status: 401, body: Data())
            }
            return WireStubResponse(status: 200, body: validResponse)
        }

        let client = DevinClient(loadCredentials: {
            [
                DevinCredentials.Credential(apiKey: "revoked-key", server: DevinClient.defaultServer),
                DevinCredentials.Credential(apiKey: "valid-key", server: DevinClient.defaultServer),
            ]
        })

        let first = try await client.fetch().get()
        XCTAssertEqual(first.usedPercent, 60, accuracy: 0.001)
        XCTAssertEqual(WireStubURLProtocol.records.count, 2)

        let beforePoll2 = WireStubURLProtocol.records.count
        let second = try await client.fetch().get()
        XCTAssertEqual(second.usedPercent, 60, accuracy: 0.001)
        XCTAssertEqual(WireStubURLProtocol.records.count - beforePoll2, 1)

        client.credentialsChanged()
        let beforePoll3 = WireStubURLProtocol.records.count
        let third = try await client.fetch().get()
        XCTAssertEqual(third.usedPercent, 60, accuracy: 0.001)
        XCTAssertEqual(WireStubURLProtocol.records.count - beforePoll3, 2)
    }

    func testGrokSecondarySettingsSubBudgetAccountScopeAndCooldown() async throws {
        let billing = fixture("grok-credits")
        let releaseStall = DispatchSemaphore(value: 0)
        defer { releaseStall.signal() }
        let clock = Mutex(now)
        let settingsStatus = Mutex(200)
        let settingsRetry = Mutex<String?>(nil)
        let stallSettings = Mutex(true)
        let settingsHits = Mutex(0)

        installStub { request, _ in
            if request.url?.path == "/v1/settings" {
                settingsHits.withLock { $0 += 1 }
                if stallSettings.withLock({ $0 }) {
                    _ = releaseStall.wait(timeout: .now() + 2)
                }
                let status = settingsStatus.withLock { $0 }
                let retry = settingsRetry.withLock { $0 }
                let headers = retry.map { ["Retry-After": $0] } ?? [:]
                let user = request.value(forHTTPHeaderField: "x-userid") ?? ""
                let label = user == "user-b" ? "Grok Pro" : "SuperGrok Heavy"
                return WireStubResponse(status: status, body: Data(#"{"subscription_tier_display":"\#(label)"}"#.utf8), headers: headers)
            }
            return WireStubResponse(status: 200, body: billing)
        }

        let currentAuth = Mutex(CredentialReaders.GrokAuth(accessToken: "tok-a", expiresAt: now.addingTimeInterval(3600), userID: "user-a"))
        let client = GrokClient(
            secondaryBudget: 0.15,
            now: { clock.withLock { $0 } },
            loadAuth: { _ in currentAuth.withLock { $0 } }
        )
        client.credentialsChanged()

        let stalled = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(stalled.usedPercent, 42.5, accuracy: 0.01)
        XCTAssertNil(stalled.planLabel)
        releaseStall.signal()
        stallSettings.withLock { $0 = false }

        let beforeCooldownCheck = settingsHits.withLock { $0 }
        _ = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(settingsHits.withLock { $0 }, beforeCooldownCheck, "Cooldown suppresses repeat hit after secondary timeout")

        clock.withLock { $0 = $0.addingTimeInterval(16 * 60) }
        let accountA = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(accountA.planLabel, "SuperGrok Heavy")

        currentAuth.withLock { $0 = CredentialReaders.GrokAuth(accessToken: "tok-b", expiresAt: now.addingTimeInterval(3600), userID: "user-b") }
        let accountB = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(accountB.planLabel, "Grok Pro", "Account switch must not reuse the previous account's plan label")

        settingsStatus.withLock { $0 = 429 }
        settingsRetry.withLock { $0 = "300" }
        clock.withLock { $0 = $0.addingTimeInterval(7 * 3600) }
        _ = try await client.fetchWithinBudget(0.6).get()
        let settingsAfter429 = settingsHits.withLock { $0 }

        clock.withLock { $0 = $0.addingTimeInterval(60) }
        _ = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(settingsHits.withLock { $0 }, settingsAfter429, "Secondary 429 Retry-After suppresses repeat calls")

        settingsStatus.withLock { $0 = 200 }
        settingsRetry.withLock { $0 = nil }
        clock.withLock { $0 = $0.addingTimeInterval(245) }
        let recovered = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(recovered.planLabel, "Grok Pro")
        XCTAssertEqual(settingsHits.withLock { $0 }, settingsAfter429 + 1)
    }

    func testOpenAISecondaryResetCreditsSubBudgetAccountScopeAndCooldown() async throws {
        let usage = fixture("openai-credits-banked")
        let releaseStall = DispatchSemaphore(value: 0)
        defer { releaseStall.signal() }
        let clock = Mutex(now)
        let creditsStatus = Mutex(200)
        let creditsRetry = Mutex<String?>(nil)
        let stallCredits = Mutex(true)
        let creditsHits = Mutex(0)
        let expiryA = "2026-10-03T00:00:00Z"
        let expiryB = "2026-10-12T00:00:00Z"

        installStub { request, _ in
            if request.url?.path == "/backend-api/wham/rate-limit-reset-credits" {
                creditsHits.withLock { $0 += 1 }
                if stallCredits.withLock({ $0 }) {
                    _ = releaseStall.wait(timeout: .now() + 2)
                }
                let status = creditsStatus.withLock { $0 }
                let retry = creditsRetry.withLock { $0 }
                let headers = retry.map { ["Retry-After": $0] } ?? [:]
                let account = request.value(forHTTPHeaderField: "ChatGPT-Account-ID") ?? ""
                let date = account == "acct-b" ? expiryB : expiryA
                let body = Data(#"{"credits":[{"expires_at":"\#(date)","is_supported_by_plan":true}]}"#.utf8)
                return WireStubResponse(status: status, body: body, headers: headers)
            }
            return WireStubResponse(status: 200, body: usage)
        }

        let currentAuth = Mutex(CredentialReaders.CodexAuth(accessToken: "tok-a", accountID: "acct-a", expiresAt: now.addingTimeInterval(3600)))
        let client = OpenAIClient(
            secondaryBudget: 0.15,
            now: { clock.withLock { $0 } },
            loadAuth: { _ in currentAuth.withLock { $0 } }
        )
        client.credentialsChanged()

        let stalled = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(stalled.banked?.available, 2)
        XCTAssertEqual(stalled.banked?.expiries, [])
        releaseStall.signal()
        stallCredits.withLock { $0 = false }

        let beforeCooldown = creditsHits.withLock { $0 }
        _ = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(creditsHits.withLock { $0 }, beforeCooldown, "Cooldown suppresses repeat hit after secondary timeout")

        clock.withLock { $0 = $0.addingTimeInterval(16 * 60) }
        let accountA = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(accountA.banked?.expiries, [JSONFlex.parseISO(expiryA)!])

        currentAuth.withLock { $0 = CredentialReaders.CodexAuth(accessToken: "tok-b", accountID: "acct-b", expiresAt: now.addingTimeInterval(3600)) }
        let accountB = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(accountB.banked?.expiries, [JSONFlex.parseISO(expiryB)!], "Account switch with same count must not reuse old expiries")

        creditsStatus.withLock { $0 = 429 }
        creditsRetry.withLock { $0 = "240" }
        clock.withLock { $0 = $0.addingTimeInterval(7 * 3600) }
        _ = try await client.fetchWithinBudget(0.6).get()
        let hitsAfter429 = creditsHits.withLock { $0 }

        clock.withLock { $0 = $0.addingTimeInterval(60) }
        _ = try await client.fetchWithinBudget(0.6).get()
        XCTAssertEqual(creditsHits.withLock { $0 }, hitsAfter429, "Secondary 429 Retry-After suppresses repeat calls")
    }


    @MainActor
    func testLiveDemandDefersHiddenSharedXAliasesWhileKeepingActiveSourceAndGrokExtraLive() async throws {
        let defaults = makeDefaults()
        defaults.set(["grok", "grokBot", "cursor", "claude"], forKey: "enabledProviders")
        let grok = WireCountingClient(provider: .grok, calls: WireCallCounter())
        let grokBot = WireCountingClient(provider: .grokBot, calls: WireCallCounter())
        let cursor = WireCountingClient(provider: .cursor, calls: WireCallCounter())
        let claude = WireCountingClient(provider: .claude, calls: WireCallCounter())
        let store = QuotaStore(
            settings: AppSettings(defaults: defaults),
            clients: [grok, grokBot, cursor, claude],
            cache: SnapshotCache(directory: try makeFolder())
        )
        store.settings.refreshMinutes = 10
        store.settings.sharedXSource = .grok
        await store.refresh(force: true)

        let burstNow = Date().addingTimeInterval(90)
        let dueDuringBurst = store.liveDueProviders(floor: 60, now: burstNow)
        XCTAssertTrue(dueDuringBurst.contains(.grok))
        XCTAssertFalse(dueDuringBurst.contains(.grokBot), "Hidden shared X alias is deferred during live burst")
        XCTAssertFalse(dueDuringBurst.contains(.cursor), "Hidden weekly Cursor alias is deferred during live burst")

        let normalDue = store.liveDueProviders(floor: 60, now: Date().addingTimeInterval(10 * 60 + 1))
        XCTAssertTrue(normalDue.contains(.grokBot))
        XCTAssertTrue(normalDue.contains(.cursor))

        store.settings.sharedXSource = .cursor
        var grokWithExtra = try XCTUnwrap(store.statuses[.grok]?.snapshot)
        grokWithExtra.windows.append(QuotaWindow(id: "on-demand", kind: .pool, title: "Extra", usedPercent: 15, resetsAt: nil))
        store.statuses[.grok] = .live(grokWithExtra)
        let dueWithExtra = store.liveDueProviders(floor: 60, now: burstNow)
        XCTAssertTrue(dueWithExtra.contains(.cursor))
        XCTAssertTrue(dueWithExtra.contains(.grok), "Grok extra usage stays live when on-demand cap exists")
        XCTAssertFalse(dueWithExtra.contains(.grokBot))
    }


    func testProviderPollingCycleAchievesOver50PercentWireByteReduction() async throws {
        let openAIPage1 = openAIDailyJSON(days: (1...12).map { ($0, 1.5) }, nextPage: "p2")
        let openAIPage2 = openAIDailyJSON(days: (13...23).map { ($0, 2.0) }, nextPage: "p3")
        let openAIPage3 = openAIDailyJSON(days: [(24, 3.0), (25, 2.5)])
        let openAITail = openAIDailyJSON(days: [(24, 3.0), (25, 2.75)])

        let anthropicFull = anthropicDailyJSON(days: (1...23).map { ($0, 180.0) } + [(24, 240.0), (25, 190.0)])
        let anthropicTail = anthropicDailyJSON(days: [(24, 240.0), (25, 210.0)])

        let xaiValidation = fixture("xai-validation")
        let xaiPrepaid = fixture("xai-prepaid-balance")
        let copilotUser = Data(#"{"login":"octocat-placeholder","id":1,"type":"User","avatar_url":"https://avatars.githubusercontent.com/u/1","html_url":"https://github.com/octocat-placeholder","name":"Octocat","bio":"Placeholder user profile payload matching GitHub /user response size"}"#.utf8)
        let copilotUsage = fixture("copilot-ai-credit-usage")
        let minimaxLegacy = fixture("minimax-coding-plan")
        let devinStatus = fixture("devin-user-status")

        let sep24Epoch = String(Int(utc(2026, 9, 24).timeIntervalSince1970))
        let sep24ISO = "2026-09-24T00:00:00Z"
        let copilotETag = "\"copilot-month-v1\""

        func configureHandler() {
            installStub { request, body in
                let host = request.url?.host ?? ""
                let path = request.url?.path ?? ""
                let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                if host == "api.openai.com" {
                    let start = query.first { $0.name == "start_time" }?.value
                    let page = query.first { $0.name == "page" }?.value
                    if start == sep24Epoch { return WireStubResponse(status: 200, body: openAITail) }
                    if page == "p2" { return WireStubResponse(status: 200, body: openAIPage2) }
                    if page == "p3" { return WireStubResponse(status: 200, body: openAIPage3) }
                    return WireStubResponse(status: 200, body: openAIPage1)
                }
                if host == "api.anthropic.com" {
                    let start = query.first { $0.name == "starting_at" }?.value
                    return WireStubResponse(status: 200, body: start == sep24ISO ? anthropicTail : anthropicFull)
                }
                if host == "management-api.x.ai" {
                    if path.hasSuffix("/validation") { return WireStubResponse(status: 200, body: xaiValidation) }
                    if path.hasSuffix("/prepaid/balance") { return WireStubResponse(status: 200, body: xaiPrepaid) }
                    return WireStubResponse(status: 404, body: Data())
                }
                if host == "api.github.com" {
                    if path == "/user" { return WireStubResponse(status: 200, body: copilotUser, headers: ["ETag": "\"user-v1\""]) }
                    if request.value(forHTTPHeaderField: "If-None-Match") == copilotETag {
                        return WireStubResponse(status: 304, body: Data(), headers: ["ETag": copilotETag])
                    }
                    return WireStubResponse(status: 200, body: copilotUsage, headers: ["ETag": copilotETag])
                }
                if host == "api.minimax.io" {
                    return path.contains("token_plan") ? WireStubResponse(status: 404, body: Data()) : WireStubResponse(status: 200, body: minimaxLegacy)
                }
                if host == "server.codeium.com" {
                    let bodyText = String(decoding: body, as: UTF8.self)
                    return bodyText.contains("revoked-devin")
                        ? WireStubResponse(status: 401, body: Data())
                        : WireStubResponse(status: 200, body: devinStatus)
                }
                return WireStubResponse(status: 404, body: Data())
            }
        }

        let devinClient = DevinClient(loadCredentials: {
            [
                DevinCredentials.Credential(apiKey: "revoked-devin", server: DevinClient.defaultServer),
                DevinCredentials.Credential(apiKey: "valid-devin", server: DevinClient.defaultServer),
            ]
        })

        let polls = 6

        var baselineBytes = 0
        var baselineRequests = 0
        for poll in 0..<polls {
            configureHandler()
            let t = now.addingTimeInterval(Double(poll * 15 * 60))
            _ = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-bench", now: t)
            _ = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "sk-ant-admin-bench", now: t)
            _ = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-bench", now: t)
            _ = try await APIKeyClient.copilotSnapshot(key: "github_pat_bench", planName: "Pro", now: t)
            _ = try await APIKeyClient.minimaxSnapshot(key: "minimax-bench", region: nil, now: t)
            _ = try await devinClient.fetch().get()
            baselineBytes += WireStubURLProtocol.totalWireBytes
            baselineRequests += WireStubURLProtocol.records.count
        }

        configureHandler()
        for poll in 0..<polls {
            let t = now.addingTimeInterval(Double(poll * 15 * 60))
            _ = try await APIKeyClient.orgSnapshot(for: .openaiOrg, key: "sk-admin-bench", now: t)
            _ = try await APIKeyClient.orgSnapshot(for: .anthropicOrg, key: "sk-ant-admin-bench", now: t)
            _ = try await APIKeyClient.orgSnapshot(for: .xaiOrg, key: "xai-bench", now: t)
            _ = try await APIKeyClient.copilotSnapshot(key: "github_pat_bench", planName: "Pro", now: t)
            _ = try await APIKeyClient.minimaxSnapshot(key: "minimax-bench", region: nil, now: t)
            _ = try await devinClient.fetch().get()
        }
        let optimizedBytes = WireStubURLProtocol.totalWireBytes
        let optimizedRequests = WireStubURLProtocol.records.count
        let byteReduction = Double(baselineBytes - optimizedBytes) / Double(baselineBytes) * 100
        let requestReduction = Double(baselineRequests - optimizedRequests) / Double(baselineRequests) * 100

        print("provider-wire-bench polls=\(polls) baseline_bytes=\(baselineBytes) optimized_bytes=\(optimizedBytes) byte_reduction=\(String(format: "%.1f", byteReduction))% baseline_reqs=\(baselineRequests) optimized_reqs=\(optimizedRequests) req_reduction=\(String(format: "%.1f", requestReduction))%")

        XCTAssertGreaterThan(byteReduction, 50.0, "Expected >50% wire byte reduction across provider cycle")
        XCTAssertGreaterThan(requestReduction, 35.0, "Expected >35% request reduction across provider cycle")
    }
}

private struct WireStubResponse: Sendable {
    var status: Int
    var body: Data
    var headers: [String: String] = [:]
}

private struct WireStubRecord: Sendable {
    var request: URLRequest
    var responseStatus: Int
    var requestBytes: Int
    var responseHeaderBytes: Int
    var responseBodyBytes: Int

    var totalBytes: Int { requestBytes + responseHeaderBytes + responseBodyBytes }
}

private final class WireStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let state = Mutex<(handler: (@Sendable (URLRequest, Data) -> WireStubResponse)?, records: [WireStubRecord])>((nil, []))

    static var handler: (@Sendable (URLRequest, Data) -> WireStubResponse)? {
        get { state.withLock { $0.handler } }
        set { state.withLock { $0.handler = newValue } }
    }

    static var records: [WireStubRecord] {
        state.withLock { $0.records }
    }

    static var totalWireBytes: Int {
        state.withLock { $0.records.reduce(0) { $0 + $1.totalBytes } }
    }

    static func reset() {
        state.withLock { $0 = (nil, []) }
    }

    private static func readBody(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.state.withLock { $0.handler }
        let request = self.request
        let body = Self.readBody(of: request)
        DispatchQueue.global(qos: .userInitiated).async {
            let stub = handler?(request, body) ?? WireStubResponse(status: 404, body: Data())
            let fields = ["Content-Type": "application/json"].merging(stub.headers) { $1 }

            let method = request.httpMethod ?? "GET"
            let pathAndQuery = (request.url?.path ?? "/") + (request.url?.query.map { "?\($0)" } ?? "")
            let reqHeaderBytes = (request.allHTTPHeaderFields ?? [:]).reduce("\(method) \(pathAndQuery) HTTP/1.1\r\n\r\n".utf8.count) {
                $0 + $1.key.utf8.count + $1.value.utf8.count + 4
            }
            let reqBodyBytes = body.count
            let respHeaderBytes = fields.reduce("HTTP/1.1 \(stub.status)\r\n\r\n".utf8.count) {
                $0 + $1.key.utf8.count + $1.value.utf8.count + 4
            }

            Self.state.withLock {
                $0.records.append(WireStubRecord(
                    request: request,
                    responseStatus: stub.status,
                    requestBytes: reqHeaderBytes + reqBodyBytes,
                    responseHeaderBytes: respHeaderBytes,
                    responseBodyBytes: stub.body.count
                ))
            }

            let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: fields)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                self.client?.urlProtocol(self, didLoad: stub.body)
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private final class WireCallCounter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
}

private struct WireCountingClient: ProviderClient {
    let provider: Provider
    let calls: WireCallCounter
    var planLabel: String? = nil

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let n = calls.next()
        let window = QuotaWindow(
            id: "weekly",
            kind: .weekly,
            title: "Weekly",
            usedPercent: Double(20 + n),
            resetsAt: Date().addingTimeInterval(3 * 86_400),
            windowSeconds: 7 * 86_400
        )
        return (try? QuotaSnapshot.headlined(by: [window], provider: provider, fetchedAt: Date(), planLabel: planLabel)).map { .success($0) } ?? .failure(.parse)
    }
}
