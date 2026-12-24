import XCTest
@testable import Tokenroom

final class CodingPlanTests: XCTestCase {
    private func fixture(_ name: String) -> Data {
        try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json"))
    }

    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!

    func testZaiWeeklyLeadsAndUsesTheExactCounts() throws {
        let snapshot = try ZaiParser.snapshot(from: fixture("zai-quota"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly", "session", "tools-monthly"])
        XCTAssertEqual(snapshot.usedPercent, 25.5, accuracy: 0.001, "(limit − remaining) / limit, not the rounded percentage")
        XCTAssertEqual(snapshot.resetsAt, now.addingTimeInterval(3 * 86_400))
        XCTAssertEqual(snapshot.windows[1].usedPercent, 17, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].resetsAt, now.addingTimeInterval(2 * 3600))
        XCTAssertEqual(snapshot.windows[2].kind, .monthly)
        XCTAssertEqual(snapshot.planLabel, "GLM Coding Pro")
    }

    func testZaiIdleSessionHasNoReset() throws {
        let snapshot = try ZaiParser.snapshot(from: fixture("zai-idle-session"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["session"])
        XCTAssertNil(snapshot.resetsAt, "A 5-hour window can't reset a month out; it hasn't started")
        XCTAssertEqual(snapshot.planLabel, "GLM Coding Lite")
    }

    func testZaiErrorsArriveAsSuccessfulResponses() {
        XCTAssertThrowsError(try ZaiParser.snapshot(from: fixture("zai-no-plan"), fetchedAt: now)) { error in
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }
        let unauthenticated = Data(#"{"code":1001,"msg":"Authentication parameter not received in Header","success":false}"#.utf8)
        XCTAssertThrowsError(try ZaiParser.snapshot(from: unauthenticated, fetchedAt: now)) { error in
            XCTAssertEqual(error as? ProviderError, .expired(Provider.zai.expiredHint))
        }
        let limited = Data(#"{"code":1302,"msg":"slow down","success":false}"#.utf8)
        XCTAssertThrowsError(try ZaiParser.snapshot(from: limited, fetchedAt: now)) { error in
            XCTAssertEqual(error as? ProviderError, .rateLimited(until: nil))
        }
    }

    func testZaiUnknownOrUnreadableLimitsThrowParseWhileEmptyLimitsStayNotEntitled() {
        let empty = Data(#"{"success":true,"data":{"limits":[]}}"#.utf8)
        XCTAssertThrowsError(try ZaiParser.snapshot(from: empty, fetchedAt: now)) { error in
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }
        for changed in [
            #"{"success":true,"data":{"limits":[{"type":"NEW_LIMIT","unit":6,"number":1,"percentage":42}]}}"#,
            #"{"success":true,"data":{"limits":[{"type":"CREDIT_LIMIT","unit":6,"number":1,"pct":42}]}}"#,
            #"{"success":true,"data":{"limits":["not-an-object"]}}"#,
        ] {
            XCTAssertThrowsError(try ZaiParser.snapshot(from: Data(changed.utf8), fetchedAt: now), changed) { error in
                XCTAssertEqual(error as? ProviderError, .parse)
            }
        }
    }

    func testOneHarmlessNewFieldLeavesZaiAndMiniMaxReadable() throws {
        for field in [#""usageAlertPercent":80"#, #""usageDetailsUrl":"""#, #""promoUsage":[]"#, #""quotaTier":"heavy""#] {
            let zai = #"{"success":true,"data":{"limits":[{"type":"CREDIT_LIMIT","unit":6,"number":1,"percentage":0,\#(field)},{"type":"NEW_LIMIT",\#(field)}],\#(field)},\#(field)}"#
            XCTAssertEqual(try ZaiParser.snapshot(from: Data(zai.utf8), fetchedAt: now).usedPercent, 0, field)
            let minimax = #"{"base_resp":{"status_code":0,\#(field)},"model_remains":[{"model_name":"general","current_interval_remaining_percent":100,\#(field)},{"model_name":"new",\#(field)}],\#(field)}"#
            XCTAssertEqual(try MiniMaxParser.snapshot(from: Data(minimax.utf8), fetchedAt: now).usedPercent, 0, field)
        }
    }

    func testZaiAndMiniMaxRejectNonFiniteAndOversizedIntegersWithoutCrashing() throws {
        for bad in [#""1e30""#, #""NaN""#, #""Infinity""#, #""-Infinity""#] {
            let zaiErr = Data(#"{"code":\#(bad),"msg":"err","success":false}"#.utf8)
            XCTAssertThrowsError(try ZaiParser.snapshot(from: zaiErr, fetchedAt: now), bad) { error in
                XCTAssertEqual(error as? ProviderError, .parse)
            }
            let miniErr = Data(#"{"base_resp":{"status_code":\#(bad)},"model_remains":[]}"#.utf8)
            XCTAssertThrowsError(try MiniMaxParser.snapshot(from: miniErr, fetchedAt: now), bad) { error in
                XCTAssertEqual(error as? ProviderError, .parse)
            }
        }
        let zaiMixed = Data(#"{"success":true,"data":{"limits":[{"type":"CREDIT_LIMIT","unit":"1e30","number":"Infinity","percentage":10},{"type":"CREDIT_LIMIT","unit":6,"number":1,"percentage":25}]}}"#.utf8)
        let zaiSnapshot = try ZaiParser.snapshot(from: zaiMixed, fetchedAt: now)
        XCTAssertEqual(zaiSnapshot.usedPercent, 25, accuracy: 0.001)

        let miniStatus = Data(#"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"general","current_interval_total_count":100,"current_interval_usage_count":20,"current_interval_status":"1e30"}]}"#.utf8)
        let miniSnapshot = try MiniMaxParser.snapshot(from: miniStatus, fetchedAt: now)
        XCTAssertEqual(miniSnapshot.usedPercent, 20, accuracy: 0.001)
    }

    func testZaiAndMiniMaxAcceptZeroEmptyMissingAndNullShapes() throws {
        let zaiZero = try ZaiParser.snapshot(from: Data(#"{"success":true,"data":{"level":null,"limits":[{"type":"CREDIT_LIMIT","unit":6,"number":1,"usage":0,"remaining":0,"percentage":0,"nextResetTime":null}]}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(zaiZero.usedPercent, 0, accuracy: 0.001)
        XCTAssertNil(zaiZero.resetsAt)
        XCTAssertNil(zaiZero.planLabel)

        let zaiZeroReset = try ZaiParser.snapshot(from: Data(#"{"success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"usage":400,"remaining":400,"percentage":0,"nextResetTime":0}]}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(zaiZeroReset.usedPercent, 0, accuracy: 0.001)
        XCTAssertNil(zaiZeroReset.resetsAt)

        for details in ["[]", "null"] {
            let zaiTools = try ZaiParser.snapshot(from: Data(#"{"success":true,"data":{"limits":[{"type":"TIME_LIMIT","unit":5,"number":1,"percentage":0,"usageDetails":\#(details)}]}}"#.utf8), fetchedAt: now)
            XCTAssertEqual(zaiTools.usedPercent, 0, accuracy: 0.001)
            XCTAssertNil(zaiTools.windows.first?.parts)
        }

        XCTAssertThrowsError(try ZaiParser.snapshot(from: Data(#"{"success":false,"code":null,"msg":"No Coding Plan"}"#.utf8), fetchedAt: now)) { error in
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }

        for miniEmpty in [
            #"{"model_remains":[]}"#,
            #"{"base_resp":null,"model_remains":[]}"#,
            #"{"base_resp":{"status_code":null},"model_remains":[]}"#,
            #"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"general","current_interval_total_count":0,"current_interval_usage_count":0,"current_interval_status":3,"current_interval_remaining_percent":null}]}"#,
        ] {
            XCTAssertThrowsError(try MiniMaxParser.snapshot(from: Data(miniEmpty.utf8), fetchedAt: now), miniEmpty) { error in
                guard case ProviderError.notEntitled = error else { return XCTFail("\(miniEmpty): \(error)") }
            }
        }

        let miniZero = try MiniMaxParser.snapshot(from: Data(#"{"base_resp":{"status_code":"0"},"model_remains":[{"model_name":"general","current_interval_total_count":0,"current_interval_usage_count":0,"current_interval_remaining_percent":100,"current_interval_status":null,"start_time":0,"end_time":0,"remains_time":0}]}"#.utf8), fetchedAt: now)
        XCTAssertEqual(miniZero.usedPercent, 0, accuracy: 0.001)
        XCTAssertNil(miniZero.resetsAt)

        let miniNonLegacyZero = try MiniMaxParser.snapshot(from: Data(#"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"general","current_interval_total_count":100,"current_interval_usage_count":0}]}"#.utf8), legacy: false, fetchedAt: now)
        XCTAssertEqual(miniNonLegacyZero.usedPercent, 0, accuracy: 0.001)

        let miniLegacyZero = try MiniMaxParser.snapshot(from: Data(#"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"general","current_interval_total_count":100,"current_interval_usage_count":100}]}"#.utf8), legacy: true, fetchedAt: now)
        XCTAssertEqual(miniLegacyZero.usedPercent, 0, accuracy: 0.001)
    }

    func testKimiRatioPoolsAndBooster() throws {
        let snapshot = try KimiCodeParser.snapshot(from: fixture("kimi-usages"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly", "session", "monthly"])
        XCTAssertEqual(snapshot.usedPercent, 12.5, accuracy: 0.001, "String ratios read as numbers")
        XCTAssertEqual(snapshot.resetsAt!.timeIntervalSince1970, now.addingTimeInterval(4 * 86_400).timeIntervalSince1970, accuracy: 1, "Nanosecond fractions parse")
        XCTAssertEqual(snapshot.windows[1].usedPercent, 62.5, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[2].usedPercent, 0.56, accuracy: 0.001)
        XCTAssertEqual(snapshot.planLabel, "Allegretto")
        let booster = try XCTUnwrap(snapshot.extra)
        XCTAssertEqual(booster.amount.remaining ?? 0, 12.34, accuracy: 0.0001, "Fixed point: 1e6 per cent")
        XCTAssertEqual(booster.amount.used ?? 0, 7.66, accuracy: 0.0001)
        XCTAssertEqual(booster.amount.limit ?? 0, 50, accuracy: 0.0001)
        XCTAssertEqual(booster.amount.unit, "usd")
    }

    func testKimiOlderCountsAndALaggingRatio() throws {
        let snapshot = try KimiCodeParser.snapshot(from: fixture("kimi-usages-legacy"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly", "session"])
        XCTAssertEqual(snapshot.usedPercent, 214.0 / 2048 * 100, accuracy: 0.001, "int64 strings")
        XCTAssertEqual(snapshot.windows[1].usedPercent, 69.5, accuracy: 0.001, "A zero ratio beside a count that shows use lags behind")
        XCTAssertEqual(snapshot.windows[1].windowSeconds, 300 * 60)
        XCTAssertNil(snapshot.planLabel)
        XCTAssertNil(snapshot.extra)
    }

    func testKimiBoosterWithoutABalanceLeftIsLeftOut() throws {
        let pools = #""usages":{"limit_7d":{"used_ratio":0.25,"reset_time":"2026-09-29T12:00:00Z"}}"#
        let missing = try KimiCodeParser.snapshot(from: Data(#"{\#(pools),"boosterWallet":{"balance":{"type":"BOOSTER","amount":"2000000000"}}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(missing.windows.map(\.id), ["weekly"])
        XCTAssertNil(missing.extra)
        let spent = try KimiCodeParser.snapshot(from: Data(#"{\#(pools),"boosterWallet":{"balance":{"type":"BOOSTER","amount":"2000000000","amountLeft":"0"}}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(spent.extra?.amount.remaining, 0)
    }

    func testMiniMaxTotalsWithoutAUsageCountAreNotAReading() throws {
        let partial = #"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"general","current_interval_total_count":1000,"current_interval_remaining_percent":60,"current_weekly_total_count":5000}]}"#
        for legacy in [false, true] {
            let snapshot = try MiniMaxParser.snapshot(from: Data(partial.utf8), legacy: legacy, fetchedAt: now)
            XCTAssertEqual(snapshot.windows.map(\.id), ["session"], "legacy \(legacy)")
            XCTAssertEqual(snapshot.usedPercent, 40, accuracy: 0.001)
        }
        let unmeasured = #"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"general","current_interval_total_count":1000,"current_weekly_total_count":5000}]}"#
        for legacy in [false, true] {
            XCTAssertThrowsError(try MiniMaxParser.snapshot(from: Data(unmeasured.utf8), legacy: legacy, fetchedAt: now)) { error in
                XCTAssertEqual(error as? ProviderError, .parse, "legacy \(legacy)")
            }
        }
    }

    func testMiniMaxTokenPlanReadsRemainingPercents() throws {
        let snapshot = try MiniMaxParser.snapshot(from: fixture("minimax-token-plan"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly", "session"], "A lane outside the plan is hidden")
        XCTAssertEqual(snapshot.usedPercent, 29, accuracy: 0.001)
        XCTAssertEqual(snapshot.resetsAt, now.addingTimeInterval(5 * 86_400))
        XCTAssertEqual(snapshot.windows[0].windowSeconds, 7 * 86_400)
        XCTAssertEqual(snapshot.windows[1].usedPercent, 4, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].resetsAt, now.addingTimeInterval(3 * 3600))
        XCTAssertEqual(snapshot.planLabel, "Token Plan Plus")
    }

    func testMiniMaxCodingPlanCountsAreWhatsLeft() throws {
        let snapshot = try MiniMaxParser.snapshot(from: fixture("minimax-coding-plan"), legacy: true, fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.title), ["MiniMax-M2"])
        XCTAssertEqual(snapshot.usedPercent, 75, accuracy: 0.001, "250 of 1,000 left")
        XCTAssertEqual(snapshot.resetsAt, now.addingTimeInterval(240), "A past end time falls back to remains_time")
        XCTAssertEqual(snapshot.planLabel, "Max")
        XCTAssertThrowsError(try MiniMaxParser.snapshot(from: fixture("minimax-invalid-key"), fetchedAt: now)) { error in
            XCTAssertEqual(error as? ProviderError, .expired(Provider.minimax.expiredHint))
        }
    }

    func testOpenCodeGoPercentsAreUsedOutOfAHundred() throws {
        let snapshot = try OpenCodeGoParser.snapshot(from: fixture("opencode-go-usage"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly", "session", "monthly"])
        XCTAssertEqual(snapshot.usedPercent, 8, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].usedPercent, 0.5, accuracy: 0.001, "0.5 means half a percent, not half")
        XCTAssertEqual(snapshot.windows[2].usedPercent, 100, "A rate-limited window is spent")
        XCTAssertEqual(snapshot.planLabel, "Go")
        XCTAssertThrowsError(try OpenCodeGoParser.snapshot(from: Data(#"{"usage":{}}"#.utf8), fetchedAt: now))
    }

    func testOpenCodeGoEntitlementError() {
        let body = Data(#"{"type":"error","error":{"type":"EntitlementError","message":"OpenCode Go subscription required."}}"#.utf8)
        guard case .notEntitled = OpenCodeGoParser.error(status: 403, body: body) else { return XCTFail("Expected notEntitled") }
        XCTAssertNil(OpenCodeGoParser.error(status: 401, body: body))
        XCTAssertNil(OpenCodeGoParser.error(status: 403, body: Data(#"{"error":{"type":"AuthError"}}"#.utf8)))
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        TokenroomHTTP.overrideSession(nil)
        StubURLProtocol.reset()
        super.tearDown()
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func writeJSON(_ object: Any, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    func testClaudeSettingsHostPicksTheRegion() throws {
        let claude = try makeFolder()
        try writeJSON(["env": ["ANTHROPIC_BASE_URL": "https://open.bigmodel.cn/api/anthropic", "ANTHROPIC_AUTH_TOKEN": "placeholder-glm"]], to: claude.appendingPathComponent("settings.json"))
        let empty = try makeFolder()
        let found = try XCTUnwrap(LocalKeys.find(.zai, claudeDirectory: claude, kimiHome: empty, opencodeData: empty))
        XCTAssertEqual(try found.credential.get(), APIKeyCredential(key: "placeholder-glm", region: "China", source: "claude-settings"))
        XCTAssertNil(LocalKeys.find(.minimax, claudeDirectory: claude, kimiHome: empty, opencodeData: empty), "A Z.ai key never goes to MiniMax")
    }

    func testKimiCLILoginIsUsedOnlyWhileValid() throws {
        let home = try makeFolder()
        let empty = try makeFolder()
        let file = home.appendingPathComponent("credentials/kimi-code.json")
        try writeJSON(["access_token": "placeholder-access", "refresh_token": "placeholder-refresh", "expires_at": now.addingTimeInterval(3600).timeIntervalSince1970], to: file)
        let found = try XCTUnwrap(LocalKeys.find(.kimiCode, claudeDirectory: empty, kimiHome: home, opencodeData: empty, now: now))
        XCTAssertEqual(try found.credential.get(), APIKeyCredential(key: "placeholder-access", region: "China", source: "kimi-cli"))
        XCTAssertEqual(found.file, file)

        let expired = try XCTUnwrap(LocalKeys.find(.kimiCode, claudeDirectory: empty, kimiHome: home, opencodeData: empty, now: now.addingTimeInterval(3600 - 30)))
        XCTAssertThrowsError(try expired.credential.get()) { error in
            XCTAssertEqual(error as? ProviderError, .expired(Provider.kimiCode.expiredHint), "Within a minute of expiry the CLI must refresh it, not Tokenroom")
        }
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(saved.contains("placeholder-refresh"), "The CLI's file is never rewritten")
    }

    func testAnExpiredKimiCLILoginGivesWayToClaudeSettings() throws {
        let home = try makeFolder()
        try writeJSON(["access_token": "placeholder-access", "expires_at": now.addingTimeInterval(-3600).timeIntervalSince1970], to: home.appendingPathComponent("credentials/kimi-code.json"))
        let claude = try makeFolder()
        try writeJSON(["env": ["ANTHROPIC_BASE_URL": "https://api.kimi.ai/coding/", "ANTHROPIC_API_KEY": "placeholder-kimi"]], to: claude.appendingPathComponent("settings.json"))
        let empty = try makeFolder()

        let found = try XCTUnwrap(LocalKeys.find(.kimiCode, claudeDirectory: claude, kimiHome: home, opencodeData: empty, now: now))
        XCTAssertEqual(try found.credential.get(), APIKeyCredential(key: "placeholder-kimi", region: "Global", source: "claude-settings"))
        XCTAssertEqual(found.file, claude.appendingPathComponent("settings.json"))
    }

    func testKimiFallsBackToClaudeSettingsAndOpenCodeReadsAuthJSON() throws {
        let claude = try makeFolder()
        try writeJSON(["env": ["ANTHROPIC_BASE_URL": "https://api.kimi.ai/coding/", "ANTHROPIC_API_KEY": "placeholder-kimi"]], to: claude.appendingPathComponent("settings.json"))
        let data = try makeFolder()
        try writeJSON(["opencode-go": ["type": "api", "key": "placeholder-go"]], to: data.appendingPathComponent("auth.json"))
        let empty = try makeFolder()

        let kimi = try XCTUnwrap(LocalKeys.find(.kimiCode, claudeDirectory: claude, kimiHome: empty, opencodeData: data))
        XCTAssertEqual(try kimi.credential.get(), APIKeyCredential(key: "placeholder-kimi", region: "Global", source: "claude-settings"))
        let go = try XCTUnwrap(LocalKeys.find(.opencodeGo, claudeDirectory: claude, kimiHome: empty, opencodeData: data))
        XCTAssertEqual(try go.credential.get(), APIKeyCredential(key: "placeholder-go", source: "opencode"))
    }

    private func stub(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        StubURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
    }

    func testAChinaKeyOnlyGoesToTheChinaHost() async throws {
        let quota = fixture("zai-quota")
        stub { _ in (200, quota) }
        _ = try await APIKeyClient.snapshot(for: .zai, key: "placeholder", region: "China")
        XCTAssertEqual(StubURLProtocol.requests.map { $0.url?.host }, ["open.bigmodel.cn"])
        XCTAssertEqual(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer placeholder")
    }

    func testMiniMaxFallsBackToTheCodingPlanEndpoint() async throws {
        let legacy = fixture("minimax-coding-plan")
        stub { request in
            request.url?.path.contains("token_plan") == true ? (404, Data()) : (200, legacy)
        }
        let snapshot = try await APIKeyClient.snapshot(for: .minimax, key: "placeholder", region: nil)
        XCTAssertEqual(snapshot.usedPercent, 75, accuracy: 0.001)
        XCTAssertEqual(StubURLProtocol.requests.map { $0.url?.path }, ["/v1/token_plan/remains", "/v1/api/openplatform/coding_plan/remains"])
        XCTAssertEqual(Set(StubURLProtocol.requests.compactMap { $0.url?.host }), ["api.minimax.io"])
    }

    func testMiniMaxFallsBackToTheCodingPlanWhenNoTokenPlanLaneIsIncluded() async throws {
        let legacy = fixture("minimax-coding-plan")
        let empty = Data(#"{"base_resp":{"status_code":0},"data":{"model_remains":[{"model_name":"general","current_interval_total_count":0,"current_interval_usage_count":0,"current_interval_status":3,"current_weekly_total_count":0,"current_weekly_usage_count":0,"current_weekly_status":3}]}}"#.utf8)
        stub { request in
            request.url?.path.contains("token_plan") == true ? (200, empty) : (200, legacy)
        }
        let snapshot = try await APIKeyClient.snapshot(for: .minimax, key: "placeholder", region: nil)
        XCTAssertEqual(snapshot.usedPercent, 75, accuracy: 0.001)
        XCTAssertEqual(StubURLProtocol.requests.map { $0.url?.path }, ["/v1/token_plan/remains", "/v1/api/openplatform/coding_plan/remains"])

        stub { request in
            request.url?.path.contains("token_plan") == true ? (200, empty) : (404, Data())
        }
        do {
            _ = try await APIKeyClient.snapshot(for: .minimax, key: "placeholder", region: nil)
            XCTFail("No lane anywhere")
        } catch {
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }
    }

    func testMiniMaxCodingPlanFailuresAreKeptAfterAnEmptyTokenPlan() async {
        let empty = Data(#"{"base_resp":{"status_code":0},"data":{"model_remains":[{"model_name":"general","current_interval_total_count":0,"current_interval_usage_count":0,"current_interval_status":3,"current_weekly_total_count":0,"current_weekly_usage_count":0,"current_weekly_status":3}]}}"#.utf8)
        func failure(_ status: Int, headers: [String: String] = [:]) async -> ProviderError? {
            StubURLProtocol.headers = headers
            stub { request in
                request.url?.path.contains("token_plan") == true ? (200, empty) : (status, Data("{}".utf8))
            }
            do {
                _ = try await APIKeyClient.snapshot(for: .minimax, key: "placeholder", region: nil)
                return nil
            } catch {
                return error as? ProviderError
            }
        }
        guard case .rateLimited(let until)? = await failure(429, headers: ["Retry-After": "120"]) else { return XCTFail("A 429 is a wait") }
        XCTAssertEqual(until?.timeIntervalSinceNow ?? 0, 120, accuracy: 5, "Its Retry-After kept")
        let down = await failure(503)
        XCTAssertEqual(down, .unreachable)
        let refused = await failure(401)
        XCTAssertEqual(refused, .expired(Provider.minimax.expiredHint))
        guard case .notEntitled? = await failure(405) else { return XCTFail("Not there: the Token Plan's reason") }
    }

    func testOpenCodeGoWithoutASubscriptionIsNotAnExpiredKey() async {
        stub { _ in (403, Data(#"{"type":"error","error":{"type":"EntitlementError","message":"OpenCode Go subscription required."}}"#.utf8)) }
        do {
            _ = try await APIKeyClient.snapshot(for: .opencodeGo, key: "placeholder", region: nil)
            XCTFail("Expected an error")
        } catch {
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }
    }

    func testAPastedKeyWinsOverOneFoundOnTheMac() async throws {
        let usage = fixture("opencode-go-usage")
        stub { _ in (200, usage) }
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false)
        defer { try? keys.remove(for: .opencodeGo) }
        var client = APIKeyClient(provider: .opencodeGo, keys: keys)
        client.localCredential = { _ in APIKeyCredential(key: "placeholder-local", source: "opencode") }

        let local = try await client.fetch().get()
        XCTAssertEqual(local.source, "opencode")
        XCTAssertEqual(StubURLProtocol.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer placeholder-local")

        try keys.save("placeholder-pasted", for: .opencodeGo, region: nil)
        let pasted = try await client.fetch().get()
        XCTAssertNil(pasted.source)
        XCTAssertEqual(StubURLProtocol.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer placeholder-pasted")
    }

    func testAnExpiredLocalLoginReportsExpired() async {
        var client = APIKeyClient(provider: .kimiCode, keys: APIKeyStore(servicePrefix: "app.tokenroom.tests.\(UUID().uuidString).", keychain: FakeKeychain().operations, usesDataProtection: false))
        client.localCredential = { _ in throw ProviderError.expired(Provider.kimiCode.expiredHint) }
        let result = await client.fetch()
        XCTAssertEqual(result, .failure(.expired(Provider.kimiCode.expiredHint)))
    }
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var headers: [String: String] = [:]
    nonisolated(unsafe) static var failure: URLError?

    static func reset() {
        handler = nil
        requests = []
        headers = [:]
        failure = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let (status, data) = Self.handler?(request) ?? (404, Data())
        let fields = ["Content-Type": "application/json"].merging(Self.headers) { $1 }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
