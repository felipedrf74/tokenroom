import XCTest
@testable import Tokenroom

final class LocalProviderTests: XCTestCase {
    private func fixture(_ name: String) -> Data {
        try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json"))
    }

    private let now = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
    private func utc(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.gregorianUTC.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    func testCopilotFreeHidesThePremiumPlaceholder() throws {
        let snapshot = try CopilotParser.snapshot(from: fixture("copilot-user-free"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["chat", "completions"])
        XCTAssertEqual(snapshot.usedPercent, 25, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[0].amount, QuotaAmount(used: 50, limit: 200, remaining: 150, unit: "messages"))
        XCTAssertEqual(snapshot.resetsAt, utc(2026, 10, 1))
        XCTAssertEqual(snapshot.windows[0].startsAt, utc(2026, 9, 1))
        XCTAssertEqual(snapshot.planLabel, "Copilot Free", "The SKU says Free even though copilot_plan says individual")
    }

    func testCopilotProLeadsWithPremiumRequestsAndHidesUnlimited() throws {
        let snapshot = try CopilotParser.snapshot(from: fixture("copilot-user-pro"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["premium_interactions"])
        XCTAssertEqual(snapshot.usedPercent, 100, "Overage reads as a full meter")
        XCTAssertEqual(snapshot.windows[0].amount, QuotaAmount(used: 312, limit: 300, remaining: 0, unit: "requests"))
        XCTAssertEqual(snapshot.resetsAt, utc(2026, 10, 1), "A date-only reset is midnight UTC")
        XCTAssertEqual(snapshot.planLabel, "Copilot Pro")
    }

    func testCopilotOneRequestIntoOverageStillShowsTheMeter() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("copilot-user-pro")) as? [String: Any])
        var snapshots = try XCTUnwrap(object["quota_snapshots"] as? [String: Any])
        var premium = try XCTUnwrap(snapshots["premium_interactions"] as? [String: Any])
        premium["remaining"] = -1
        premium["quota_remaining"] = -1.0
        premium["percent_remaining"] = -0.33
        premium["overage_count"] = 1
        snapshots["premium_interactions"] = premium
        object["quota_snapshots"] = snapshots
        let snapshot = try CopilotParser.snapshot(from: JSONSerialization.data(withJSONObject: object), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["premium_interactions"], "-1 left is overage, not unlimited")
        XCTAssertEqual(snapshot.windows[0].amount, QuotaAmount(used: 301, limit: 300, remaining: 0, unit: "requests"))
    }

    func testCopilotOlderFreeShape() throws {
        let snapshot = try CopilotParser.snapshot(from: fixture("copilot-user-legacy"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["chat", "completions"])
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [50, 50])
        XCTAssertEqual(snapshot.resetsAt, utc(2026, 10, 15))
    }

    func testCopilotTokenBillingCountsAICredits() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("copilot-user-pro")) as? [String: Any])
        object["token_based_billing"] = true
        let snapshot = try CopilotParser.snapshot(from: JSONSerialization.data(withJSONObject: object), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.title), ["AI credits"])
        XCTAssertEqual(snapshot.windows[0].id, "premium_interactions", "Same bucket, same ID, so history carries on")
        XCTAssertEqual(snapshot.windows[0].amount?.unit, "credits")
        XCTAssertEqual(snapshot.primaryTitle, "AI credits")
        XCTAssertEqual(try CopilotParser.snapshot(from: fixture("copilot-user-free"), fetchedAt: now).windows.map(\.title), ["Chat", "Completions"], "Only the premium bucket is renamed")
    }

    func testCopilotBillingSumsGrossQuantityAcrossModels() throws {
        XCTAssertEqual(try CopilotBilling.used(from: fixture("copilot-ai-credit-usage")), 600.5, accuracy: 0.0001, "What the plan covered counts too")
        XCTAssertEqual(try CopilotBilling.used(from: Data(#"{"usageItems":[]}"#.utf8)), 0)
        XCTAssertThrowsError(try CopilotBilling.used(from: Data(#"{"timePeriod":{"year":2026,"month":9}}"#.utf8)))
        XCTAssertEqual(try CopilotBilling.login(from: Data(#"{"login":"octocat-placeholder","id":1}"#.utf8)), "octocat-placeholder")
        XCTAssertThrowsError(try CopilotBilling.login(from: Data(#"{"login":""}"#.utf8)))
    }

    func testCopilotBillingSchemaChangesFailHonestlyInsteadOfReturningZero() throws {
        XCTAssertEqual(try CopilotBilling.used(from: Data(#"{"usageItems":[{"grossQuantity":0}]}"#.utf8)), 0)
        for changed in [
            #"{"usageItems":[{"quantity":42}]}"#,
            #"{"usageItems":[{"grossQuantity":"unknown"}]}"#,
            #"{"usageItems":[{"grossQuantity":"NaN"}]}"#,
            #"{"usageItems":["not-an-object"]}"#,
            #"{"usageItems":[{"grossQuantity":10},{"quantity":5}]}"#,
        ] {
            XCTAssertThrowsError(try CopilotBilling.used(from: Data(changed.utf8)), changed) { error in
                XCTAssertEqual(error as? ProviderError, .parse)
            }
        }
    }

    func testCopilotBillingPlans() throws {
        let pro = try CopilotBilling.snapshot(used: 600.5, plan: CopilotBilling.plan(named: "Pro"), now: now)
        let credits = try XCTUnwrap(pro.windows.first)
        XCTAssertEqual(credits.id, "premium_interactions", "The login's ID for the same bucket, so history and alerts carry on when the source changes")
        XCTAssertEqual(credits.title, "AI credits")
        XCTAssertEqual(credits.usedPercent, 600.5 / 1_500 * 100, accuracy: 0.001)
        XCTAssertEqual(credits.amount, QuotaAmount(used: 600.5, limit: 1_500, remaining: 899.5, unit: "credits"))
        XCTAssertTrue(credits.isMetered)
        XCTAssertEqual(pro.planLabel, "Copilot Pro")

        let yearly = try XCTUnwrap(CopilotBilling.snapshot(used: 312, plan: CopilotBilling.plan(named: "Pro, yearly"), now: now).windows.first)
        XCTAssertEqual(yearly.id, "premium_interactions", "Yearly plans from before June 2026 still count premium requests")
        XCTAssertEqual(yearly.amount?.unit, "requests")
        XCTAssertEqual(yearly.usedPercent, 100)
        XCTAssertEqual(yearly.amount?.remaining, 0)

        let free = try XCTUnwrap(CopilotBilling.snapshot(used: 40, plan: CopilotBilling.plan(named: "Free"), now: now).windows.first)
        XCTAssertFalse(free.isMetered, "No published allowance: an amount, not a meter")
        XCTAssertEqual(free.usedPercent, 0)
        XCTAssertNil(free.amount?.limit)
        XCTAssertNil(free.amount?.remaining)

        XCTAssertEqual(CopilotBilling.plan(named: nil).name, "Pro")
        XCTAssertEqual(CopilotBilling.plan(named: "Something new").name, "Pro")
    }

    func testCopilotBillingMonthIsUTC() throws {
        let lastEvening = Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 30))!
        let december = CopilotBilling.month(containing: lastEvening)
        XCTAssertEqual(december.start, utc(2026, 12, 1))
        XCTAssertEqual(december.end, utc(2027, 1, 1))
        XCTAssertEqual(december.year, 2026)
        XCTAssertEqual(december.month, 12)
        let september = CopilotBilling.month(containing: Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 22, minute: 30))!)
        XCTAssertEqual(september.month, 9)
        XCTAssertEqual(september.end, utc(2026, 10, 1))
        let snapshot = try CopilotBilling.snapshot(used: 10, plan: CopilotBilling.plan(named: "Pro"), now: lastEvening)
        XCTAssertEqual(snapshot.resetsAt, utc(2027, 1, 1))
        XCTAssertEqual(snapshot.windows.first?.startsAt, utc(2026, 12, 1))
    }

    func testCopilotFallsBackOnlyWhenTheLoginCantBeUsed() {
        XCTAssertTrue(CopilotClient.fallsBack(after: .expired(Provider.copilot.expiredHint), status: 401))
        XCTAssertTrue(CopilotClient.fallsBack(after: .signedOut(Provider.copilot.signInHint), status: nil))
        for status in [400, 404, 422] {
            XCTAssertTrue(CopilotClient.fallsBack(after: .unreachable, status: status), "\(status)")
        }
        XCTAssertFalse(CopilotClient.fallsBack(after: .unreachable, status: 503))
        XCTAssertFalse(CopilotClient.fallsBack(after: .rateLimited(until: nil), status: 429))
        XCTAssertFalse(CopilotClient.fallsBack(after: .unreachable, status: nil), "No answer at all")
    }

    func testCopilotWithoutQuotasIsNotEntitled() {
        XCTAssertThrowsError(try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"business","quota_snapshots":{}}"#.utf8), fetchedAt: now)) { error in
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }
        let allUnlimited = Data(#"{"copilot_plan":"enterprise","quota_snapshots":{"chat":{"entitlement":-1,"unlimited":true},"premium_interactions":{"entitlement":0}}}"#.utf8)
        XCTAssertThrowsError(try CopilotParser.snapshot(from: allUnlimited, fetchedAt: now)) { error in
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }
    }

    func testCopilotSchemaChangesThrowParseInsteadOfNotEntitled() {
        for changed in [
            #"{"copilot_plan":"pro","quota_snapshots":{"ai_credits":{"entitlement":300,"remaining":100,"percent_remaining":33.3}}}"#,
            #"{"copilot_plan":"pro","quota_snapshots":{"premium_interactions":{"entitlement":300,"left":100}}}"#,
            #"{"copilot_plan":"pro","quotas":{"premium_interactions":{"entitlement":300,"remaining":100}}}"#,
            #"{"copilot_plan":"free","limited_user_quotas":{"prompts":10},"monthly_quotas":{"prompts":100}}"#,
            #"{"chat_enabled":false,"quota_snapshots":[]}"#,
            #"{}"#,
        ] {
            XCTAssertThrowsError(try CopilotParser.snapshot(from: Data(changed.utf8), fetchedAt: now), changed) { error in
                XCTAssertEqual(error as? ProviderError, .parse)
            }
        }
    }

    func testOneHarmlessNewFieldLeavesCopilotAndDevinReadable() throws {
        func outcome(_ read: () throws -> QuotaSnapshot) -> String {
            do { return "\(Int(try read().usedPercent))%" }
            catch ProviderError.notEntitled { return "no plan" }
            catch ProviderError.parse { return "unreadable" }
            catch { return "\(error)" }
        }
        let unlimited = #""chat":{"entitlement":-1,"unlimited":true},"premium_interactions":{"entitlement":0}"#
        let pro = #""premium_interactions":{"entitlement":300,"remaining":300,"percent_remaining":100}"#
        for (field, withoutLimits) in [
            (#""agents":{"entitlement":-1,"unlimited":true}"#, "no plan"),
            (#""agents":{"has_quota":false,"entitlement":0,"quota_reset_at":1790467200}"#, "no plan"),
            (#""agents":{"entitlement":0,"remaining":0}"#, "no plan"),
            (#""agents":{}"#, "no plan"),
            (#""reset_info":{"next":1790467200}"#, "no plan"),
            (#""timestamp_utc":"2026-09-25T11:58:00.000Z""#, "no plan"),
            (#""agents":{"entitlement":300,"remaining":100}"#, "unreadable"),
            (#""agents":{"total":300,"left":100}"#, "unreadable"),
            (#""items":[{"id":"agents","entitlement":300}]"#, "unreadable"),
        ] {
            XCTAssertEqual(outcome { try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"enterprise","quota_snapshots":{\#(unlimited),\#(field)}}"#.utf8), fetchedAt: now) }, withoutLimits, field)
            XCTAssertEqual(outcome { try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"pro","quota_snapshots":{\#(pro),\#(field)}}"#.utf8), fetchedAt: now) }, "0%", field)
        }
        for (left, limits, expected) in [
            (#""agents":0"#, #""agents":0"#, "no plan"),
            (#""reset_day":15"#, #""note":"none""#, "no plan"),
            (#""agents":10"#, #""agents":100"#, "unreadable"),
        ] {
            XCTAssertEqual(outcome { try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"free","limited_user_quotas":{\#(left)},"monthly_quotas":{\#(limits)}}"#.utf8), fetchedAt: now) }, expected, left)
        }
        for (field, withoutLimits) in [
            (#""planStart":"2026-09-01T00:00:00Z""#, "no plan"),
            (#""usageAlertPercent":80"#, "no plan"),
            (#""weeklyUsagePercent":0"#, "no plan"),
            (#""gracePeriodStatus":"NONE""#, "no plan"),
            (#""weeklyUsagePercent":40"#, "unreadable"),
            (#""monthlyQuotaRemainingPercent":60"#, "unreadable"),
        ] {
            XCTAssertEqual(outcome { try DevinParser.snapshot(from: Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":"Enterprise"},\#(field)}}}"#.utf8), fetchedAt: now) }, withoutLimits, field)
            XCTAssertEqual(outcome { try DevinParser.snapshot(from: Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":"Pro"},"weeklyQuotaRemainingPercent":100,\#(field)}}}"#.utf8), fetchedAt: now) }, "0%", field)
        }
    }

    func testCopilotAccountWithoutPlanReturnsNotEntitledAndCachesFallback() {
        for offPlan in [
            #"{"access_type_sku":"no_auth_limited_copilot","can_signup_for_limited":true,"chat_enabled":false,"copilot_plan":"individual"}"#,
            #"{"chat_enabled":false,"copilot_plan":"unknown","quota_snapshots":null}"#,
            #"{"can_signup_for_limited":true,"limited_user_quotas":null,"monthly_quotas":null}"#,
        ] {
            XCTAssertThrowsError(try CopilotParser.snapshot(from: Data(offPlan.utf8), fetchedAt: now), offPlan) { error in
                guard case ProviderError.notEntitled = error else { return XCTFail("\(offPlan): \(error)") }
                XCTAssertTrue(CopilotClient.isPermanentFallback(failure: error as! ProviderError, status: 200))
            }
        }
    }

    func testCopilotParsersAcceptZeroEmptyMissingAndNullShapes() throws {
        for emptyPlan in [
            #"{"copilot_plan":"enterprise","quota_snapshots":{"chat":null,"completions":{"unlimited":true},"premium_interactions":{"has_quota":false}}}"#,
            #"{"copilot_plan":"free","limited_user_quotas":{},"monthly_quotas":{}}"#,
            #"{"copilot_plan":"free","limited_user_quotas":{"chat":0,"completions":null},"monthly_quotas":{"chat":0,"completions":null}}"#,
            #"{"copilot_plan":"free","limited_user_quotas":{"chat":0},"monthly_quotas":{}}"#,
        ] {
            XCTAssertThrowsError(try CopilotParser.snapshot(from: Data(emptyPlan.utf8), fetchedAt: now), emptyPlan) { error in
                guard case ProviderError.notEntitled = error else { return XCTFail("\(emptyPlan): \(error)") }
            }
        }

        let zeroUsed = try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"pro","quota_snapshots":{"premium_interactions":{"entitlement":300,"remaining":300,"percent_remaining":100}}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(zeroUsed.usedPercent, 0, accuracy: 0.01)

        let fullUsed = try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"pro","quota_snapshots":{"premium_interactions":{"entitlement":300,"remaining":0,"percent_remaining":0}}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(fullUsed.usedPercent, 100, accuracy: 0.01)

        let legacyZero = try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"free","limited_user_quotas":{"chat":500},"monthly_quotas":{"chat":500}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(legacyZero.usedPercent, 0, accuracy: 0.01)

        let legacyFull = try CopilotParser.snapshot(from: Data(#"{"copilot_plan":"free","limited_user_quotas":{"chat":0},"monthly_quotas":{"chat":500}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(legacyFull.usedPercent, 100, accuracy: 0.01)

        XCTAssertEqual(try CopilotBilling.used(from: Data(#"{"usageItems":[]}"#.utf8)), 0)
        XCTAssertEqual(try CopilotBilling.used(from: Data(#"{"usageItems":[{"grossQuantity":0,"netAmount":0,"model":null}]}"#.utf8)), 0)
        XCTAssertEqual(try CopilotBilling.used(from: Data(#"{"usageItems":[{"grossQuantity":"0","netAmount":null}]}"#.utf8)), 0)
        XCTAssertEqual(try CopilotBilling.used(from: Data(#"{"usageItems":[{"grossQuantity":12.5}]}"#.utf8)), 12.5)
    }

    func testGhHostsFileGivesTheActiveUserAndOnlyGithubComTokens() {
        let keyring = """
        github.com:
            git_protocol: https
            users:
                octocat-placeholder:
            user: octocat-placeholder
        """
        XCTAssertEqual(CopilotCredentials.ghHost(keyring)?.user, "octocat-placeholder")
        XCTAssertNil(CopilotCredentials.ghHost(keyring)?.token, "Tokens kept in the Keychain aren't in the file")

        let plain = """
        enterprise.example:
            user: someone
            oauth_token: placeholder-enterprise
        github.com:
            users:
                octocat-placeholder:
                    oauth_token: placeholder-nested
            oauth_token: "placeholder-plain"
            user: octocat-placeholder
        """
        XCTAssertEqual(CopilotCredentials.ghHost(plain)?.token, "placeholder-plain")
        XCTAssertNil(CopilotCredentials.ghHost("enterprise.example:\n    oauth_token: placeholder\n"), "Enterprise tokens go to other hosts")
    }

    func testCopilotAppsFileAndKeyringWrapping() throws {
        let config = try makeFolder()
        let apps = config.appendingPathComponent("github-copilot/apps.json")
        try FileManager.default.createDirectory(at: apps.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"github.com:Iv1.placeholder":{"user":"octocat-placeholder","oauth_token":"placeholder-app"}}"#.utf8).write(to: apps)
        XCTAssertEqual(CopilotCredentials.copilotToken(configDirectory: config), "placeholder-app")
        XCTAssertNotNil(CopilotCredentials.sessionStamp(configDirectory: config))

        XCTAssertEqual(CopilotCredentials.decodeKeyring("go-keyring-base64:" + Data("placeholder".utf8).base64EncodedString()), "placeholder")
        XCTAssertEqual(CopilotCredentials.decodeKeyring("go-keyring-encoded:706c616365686f6c646572"), "placeholder")
        XCTAssertEqual(CopilotCredentials.decodeKeyring("placeholder"), "placeholder")
    }

    func testAnExpiredCursorKeychainTokenGivesWayToACurrentDatabaseToken() throws {
        let folder = try makeFolder()
        let expired = Self.jwt(expiringAt: now.addingTimeInterval(-3600))
        let current = Self.jwt(expiringAt: now.addingTimeInterval(30 * 86_400))
        let database = folder.appendingPathComponent("state.vscdb")
        try makeItemTable(database, key: "cursorAuth/accessToken", value: current)
        func token(keychain: String?, database: URL) throws -> String {
            try CredentialReaders.cursorAccessToken(keychain: { _ in keychain }, database: database, usesCache: false, now: now)
        }

        XCTAssertEqual(try token(keychain: expired, database: database), current)
        let newer = Self.jwt(expiringAt: now.addingTimeInterval(60 * 86_400))
        XCTAssertEqual(try token(keychain: newer, database: database), newer, "A current Keychain token stays first")
        XCTAssertEqual(try token(keychain: "placeholder-opaque", database: database), "placeholder-opaque", "A token that isn't a JWT is the server's to judge")

        let older = folder.appendingPathComponent("older.vscdb")
        try makeItemTable(older, key: "cursorAuth/accessToken", value: Self.jwt(expiringAt: now.addingTimeInterval(-86_400)))
        XCTAssertEqual(try token(keychain: expired, database: older), expired, "Both expired: the Keychain's, as before")
        XCTAssertEqual(try token(keychain: expired, database: folder.appendingPathComponent("missing.vscdb")), expired)
    }

    func testARefusedCursorKeychainTokenIsntTriedFirstAgain() throws {
        CredentialReaders.forgetCursorRefusal()
        defer {
            CredentialReaders.invalidateCaches()
            CredentialReaders.forgetCursorRefusal()
        }
        let folder = try makeFolder()
        let revoked = Self.jwt(expiringAt: now.addingTimeInterval(31 * 86_400))
        let working = Self.jwt(expiringAt: now.addingTimeInterval(21 * 86_400))
        let database = folder.appendingPathComponent("state.vscdb")
        try makeItemTable(database, key: "cursorAuth/accessToken", value: working)
        func token(keychain: String, database: URL = database) throws -> String {
            try CredentialReaders.cursorAccessToken(keychain: { _ in keychain }, database: database, usesCache: false, now: now)
        }

        XCTAssertEqual(try token(keychain: revoked), revoked, "Current, so first")
        XCTAssertEqual(CredentialReaders.cursorTokenAfterRefusal(of: revoked, database: database, now: now), working)
        XCTAssertEqual(try token(keychain: revoked), working, "Refused: the database's first from now on")
        XCTAssertNil(CredentialReaders.cursorTokenAfterRefusal(of: working, database: database, now: now), "Both refused: nothing else to try")
        XCTAssertEqual(try token(keychain: revoked), working, "A database token refused doesn't take the Keychain's place")

        let expired = folder.appendingPathComponent("expired.vscdb")
        try makeItemTable(expired, key: "cursorAuth/accessToken", value: Self.jwt(expiringAt: now.addingTimeInterval(-3600)))
        XCTAssertNil(CredentialReaders.cursorTokenAfterRefusal(of: revoked, database: expired, now: now), "An expired database token can only fail")
        XCTAssertEqual(try token(keychain: revoked, database: expired), revoked, "With nothing better, the Keychain's is still tried: a refusal may not last")

        let signedInAgain = Self.jwt(expiringAt: now.addingTimeInterval(41 * 86_400))
        XCTAssertEqual(try token(keychain: signedInAgain), signedInAgain, "A new Keychain token goes first again")
    }

    func testTokenExpiryReadsOnlyAJWTsExp() {
        XCTAssertTrue(CredentialReaders.tokenHasExpired(Self.jwt(expiringAt: now.addingTimeInterval(-1)), now: now))
        XCTAssertFalse(CredentialReaders.tokenHasExpired(Self.jwt(expiringAt: now.addingTimeInterval(60)), now: now))
        XCTAssertFalse(CredentialReaders.tokenHasExpired("placeholder", now: now))
        XCTAssertFalse(CredentialReaders.tokenHasExpired("placeholder.not-base64.placeholder", now: now), "Claims that can't be read count as current")
    }

    private static func jwt(expiringAt date: Date) -> String {
        func part(_ json: String) -> String {
            Data(json.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return [part(#"{"alg":"none"}"#), part(#"{"exp":\#(Int(date.timeIntervalSince1970))}"#), "placeholder"].joined(separator: ".")
    }

    private func makeItemTable(_ url: URL, key: String, value: String) throws {
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [url.path, "CREATE TABLE ItemTable (key TEXT, value TEXT); INSERT INTO ItemTable VALUES ('\(key)', '\(value)');"]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0)
    }

    func testDevinRemainingPercentsAndOverage() throws {
        let snapshot = try DevinParser.snapshot(from: fixture("devin-user-status"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly", "daily"])
        XCTAssertEqual(snapshot.usedPercent, 60, accuracy: 0.001)
        XCTAssertEqual(snapshot.resetsAt, now.addingTimeInterval(3 * 86_400), "Unix seconds as int64 strings")
        XCTAssertEqual(snapshot.windows[1].usedPercent, 0)
        XCTAssertEqual(snapshot.planLabel, "Pro")
        XCTAssertEqual(snapshot.extra?.amount.remaining ?? 0, 964.22, accuracy: 0.0001)
    }

    func testDevinMissingPercentBesideAResetIsExhausted() throws {
        let snapshot = try DevinParser.snapshot(from: fixture("devin-user-status-exhausted"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly"])
        XCTAssertEqual(snapshot.usedPercent, 100, "Proto3 JSON leaves out a zero")
        XCTAssertNil(snapshot.extra, "A negative overage balance isn't money left")
        let changed = Data(#"{"userStatus":{"planStatus":{"weeklyQuotaRemainingPercent":"lots","weeklyQuotaResetAtUnix":"1790000000"}}}"#.utf8)
        XCTAssertThrowsError(try DevinParser.snapshot(from: changed, fetchedAt: now), "A percent that isn't a number is a schema change, not an empty quota")
    }

    func testDevinSchemaChangesThrowParseWhileEmptyPlanStaysNotEntitled() {
        let empty = Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":"Enterprise"}}}}"#.utf8)
        XCTAssertThrowsError(try DevinParser.snapshot(from: empty, fetchedAt: now)) { error in
            guard case ProviderError.notEntitled = error else { return XCTFail("\(error)") }
        }
        for changed in [
            #"{"userStatus":{"planStatus":{"planInfo":{"planName":"Pro","billingStrategy":"BILLING_STRATEGY_QUOTA"},"weeklyUsagePercent":40}}}"#,
            #"{"userStatus":{"planStatus":{"planInfo":{"planName":"Pro","billingStrategy":"BILLING_STRATEGY_QUOTA"}}}}"#,
            #"{"userStatus":{"planStatus":{"weeklyQuotaResetAtUnix":"not-a-timestamp"}}}"#,
        ] {
            XCTAssertThrowsError(try DevinParser.snapshot(from: Data(changed.utf8), fetchedAt: now), changed) { error in
                XCTAssertEqual(error as? ProviderError, .parse)
            }
        }
    }

    func testDevinAcceptsZeroEmptyMissingAndNullShapes() throws {
        for emptyPlan in [
            #"{"userStatus":{"planStatus":{"planInfo":{"planName":"Enterprise"},"weeklyQuotaResetAtUnix":0,"dailyQuotaResetAtUnix":0}}}"#,
            #"{"userStatus":{"planStatus":{"planInfo":{"planName":"Enterprise"},"weeklyQuotaResetAtUnix":"0","dailyQuotaResetAtUnix":""}}}"#,
            #"{"userStatus":{"planStatus":{"planInfo":{"planName":"Enterprise"},"weeklyQuotaRemainingPercent":null,"weeklyQuotaResetAtUnix":null,"overageBalanceMicros":"0"}}}"#,
        ] {
            XCTAssertThrowsError(try DevinParser.snapshot(from: Data(emptyPlan.utf8), fetchedAt: now), emptyPlan) { error in
                guard case ProviderError.notEntitled = error else { return XCTFail("\(emptyPlan): \(error)") }
            }
        }

        let zeroUsed = try DevinParser.snapshot(from: Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":""},"weeklyQuotaRemainingPercent":100,"weeklyQuotaResetAtUnix":0,"overageBalanceMicros":0}}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(zeroUsed.usedPercent, 0, accuracy: 0.01)
        XCTAssertNil(zeroUsed.resetsAt)
        XCTAssertNil(zeroUsed.planLabel)
        XCTAssertNil(zeroUsed.extra)

        let zeroRemaining = try DevinParser.snapshot(from: Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":"Pro"},"weeklyQuotaRemainingPercent":0,"weeklyQuotaResetAtUnix":null}}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(zeroRemaining.usedPercent, 100, accuracy: 0.01)
        XCTAssertNil(zeroRemaining.resetsAt)

        let nullRemainingWithReset = try DevinParser.snapshot(from: Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":"Pro"},"weeklyQuotaRemainingPercent":null,"weeklyQuotaResetAtUnix":"1790510400"}}}"#.utf8), fetchedAt: now)
        XCTAssertEqual(nullRemainingWithReset.usedPercent, 100, accuracy: 0.01)
        XCTAssertNotNil(nullRemainingWithReset.resetsAt)
    }

    @MainActor
    func testDevinDailyOnlyWithHideDailyDoesNotAssumeSevenDayPace() throws {
        let reset = now
        let resetUnix = Int(reset.timeIntervalSince1970)
        func body(remaining: Int) -> Data {
            Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":"Pro","hideDailyQuota":true},"dailyQuotaRemainingPercent":\#(remaining),"dailyQuotaResetAtUnix":"\#(resetUnix)"}}}"#.utf8)
        }

        let fourDaysBefore = reset.addingTimeInterval(-4 * 86_400)
        let twentyFiveHoursBefore = reset.addingTimeInterval(-25 * 3_600)
        let twentyThreeHoursBefore = reset.addingTimeInterval(-23 * 3_600)
        let twelveHoursBefore = reset.addingTimeInterval(-12 * 3_600)

        let earlySnap = try DevinParser.snapshot(from: body(remaining: 60), fetchedAt: fourDaysBefore)
        let beforeLastDay = try DevinParser.snapshot(from: body(remaining: 40), fetchedAt: twentyFiveHoursBefore)
        let onLastDay = try DevinParser.snapshot(from: body(remaining: 15), fetchedAt: twentyThreeHoursBefore)
        let shortSnap = try DevinParser.snapshot(from: body(remaining: 10), fetchedAt: twelveHoursBefore)

        for snap in [earlySnap, beforeLastDay, onLastDay, shortSnap] {
            let window = try XCTUnwrap(snap.windows.first)
            XCTAssertEqual(window.id, "usage")
            XCTAssertEqual(window.kind, .pool)
            XCTAssertNil(window.windowSeconds)
            XCTAssertNil(Pace.windowLength(kind: window.kind, resetsAt: try XCTUnwrap(window.resetsAt), startsAt: nil, windowSeconds: window.windowSeconds))
        }

        let history = HistoryStore(directory: nil)
        history.record(earlySnap, now: fourDaysBefore)
        history.record(beforeLastDay, now: twentyFiveHoursBefore)
        history.record(onLastDay, now: twentyThreeHoursBefore)
        let weeks = history.weeks(for: .devin)
        XCTAssertEqual(Array(weeks.keys), ["usage"])
        XCTAssertEqual(weeks["usage"]?.points.map(\.used), [40, 60, 85])

        var prefs = AlertPreferences()
        prefs.quietHours = false
        let previous = RelayProvider(provider: .devin, status: .live(beforeLastDay), checkedAt: twentyFiveHoursBefore)
        let current = RelayProvider(provider: .devin, status: .live(onLastDay), checkedAt: twentyThreeHoursBefore)
        let alerts = AlertRules.alerts(previous: previous, current: current, preferences: prefs, now: twentyThreeHoursBefore)
        XCTAssertEqual(alerts.filter { $0.kind == .threshold }.map(\.level), [80])
    }

    func testDevinRequestCarriesTheKeyInItsBody() throws {
        let body = try JSONFlex.object(from: DevinParser.requestBody(apiKey: "placeholder"))
        let metadata = try XCTUnwrap(JSONFlex.dictionary(body["metadata"]))
        XCTAssertEqual(JSONFlex.string(metadata["apiKey"]), "placeholder")
        XCTAssertEqual(JSONFlex.string(metadata["ideName"]), "devin")
    }

    func testDevinCredentialsCLIFirstThenAppsWithoutDuplicates() throws {
        let folder = try makeFolder()
        let cli = folder.appendingPathComponent("credentials.toml")
        try Data("""
        # Devin CLI
        windsurf_api_key = "placeholder-cli"
        api_server_url = "http://insecure.example"
        [other]
        windsurf_api_key = "ignored"
        """.utf8).write(to: cli)
        let devin = folder.appendingPathComponent("devin.vscdb")
        let windsurf = folder.appendingPathComponent("windsurf.vscdb")
        try makeStateDatabase(devin, apiKey: "placeholder-cli")
        try makeStateDatabase(windsurf, apiKey: "placeholder-windsurf")

        let credentials = DevinCredentials.all(cliCredentials: cli, appDatabases: [devin, windsurf, folder.appendingPathComponent("missing.vscdb")])
        XCTAssertEqual(credentials.map(\.apiKey), ["placeholder-cli", "placeholder-windsurf"])
        XCTAssertEqual(credentials.first?.server, DevinClient.defaultServer, "A custom server only over https")
    }

    private func makeStateDatabase(_ url: URL, apiKey: String) throws {
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [url.path, "CREATE TABLE ItemTable (key TEXT, value TEXT); INSERT INTO ItemTable VALUES ('windsurfAuthStatus', '{\"apiKey\":\"\(apiKey)\"}');"]
        try sqlite.run()
        sqlite.waitUntilExit()
    }

    func testAgyUsageKeepsUnknownFractionsUnknown() throws {
        let snapshot = try AntigravityParser.snapshot(from: fixture("agy-usage"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["gemini-weekly", "gemini-5h", "3p-5h"], "A bucket with no fraction is left out, not shown as 0% or 100%")
        XCTAssertEqual(snapshot.usedPercent, 14, accuracy: 0.001)
        XCTAssertEqual(snapshot.primaryTitle, "Gemini weekly")
        XCTAssertEqual(snapshot.windows[1].usedPercent, 5, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[2].usedPercent, 0, accuracy: 0.001)
    }

    func testAntigravityServerSpellings() throws {
        let snapshot = try AntigravityParser.snapshot(from: fixture("antigravity-remote"), fetchedAt: now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["gemini-weekly", "3p-weekly"])
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [50, 25])
    }

    func testAntigravityUnknownBucketsAndFailures() throws {
        let perModel = Data(#"{"groups":[{"name":"Models","buckets":[{"id":"gemini-pro","window":"weekly","remaining_fraction":0.3}]}]}"#.utf8)
        let snapshot = try AntigravityParser.snapshot(from: perModel, fetchedAt: now)
        XCTAssertEqual(snapshot.windows.first?.kind, .weekly)
        XCTAssertEqual(snapshot.usedPercent, 70, accuracy: 0.001)

        let signedOut = Data(#"{"status":"ERROR","error":"You are not logged in."}"#.utf8)
        XCTAssertThrowsError(try AntigravityParser.snapshot(from: signedOut, fetchedAt: now)) { error in
            XCTAssertEqual(error as? ProviderError, .signedOut(Provider.antigravity.signInHint))
        }
    }

    func testAntigravityCachesVersionPerResolvedBinaryAndParsesNonZeroJSONErrors() throws {
        let folder = try makeFolder()
        let logFile = folder.appendingPathComponent("calls.log")
        let bodyFile = folder.appendingPathComponent("body.json")
        let codeFile = folder.appendingPathComponent("code.txt")
        let usageBody = try String(decoding: fixture("agy-usage"), as: UTF8.self)
        try usageBody.write(to: bodyFile, atomically: true, encoding: .utf8)
        try "0".write(to: codeFile, atomically: true, encoding: .utf8)

        func makeBinary(name: String, version: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            let script = """
            #!/bin/sh
            if [ "$1" = "--version" ]; then
              echo "version:\(version)" >> "\(logFile.path)"
              echo "agy \(version)"
              exit 0
            fi
            echo "usage" >> "\(logFile.path)"
            cat "\(bodyFile.path)"
            exit $(cat "\(codeFile.path)")
            """
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }

        let currentBin = try makeBinary(name: "agy-new", version: "1.2.0")
        let oldBin = try makeBinary(name: "agy-old", version: "1.0.5")
        let link = folder.appendingPathComponent("agy")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: currentBin)

        let first = AntigravityClient.read(now: now, agy: link, hasLogin: { true })
        let second = AntigravityClient.read(now: now, agy: link, hasLogin: { true })
        XCTAssertEqual(try first.get().usedPercent, 14, accuracy: 0.001)
        XCTAssertEqual(try second.get().usedPercent, 14, accuracy: 0.001)
        let lines = try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.filter { $0 == "version:1.2.0" }.count, 1, "agy --version must be cached per resolved binary stamp")
        XCTAssertEqual(lines.filter { $0 == "usage" }.count, 2)

        try "1".write(to: codeFile, atomically: true, encoding: .utf8)
        try #"{"status":"ERROR","error":"You are not logged in."}"#.write(to: bodyFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(AntigravityClient.read(now: now, agy: link, hasLogin: { true }), .failure(.signedOut(Provider.antigravity.signInHint)))

        try #"{"status":"ERROR","error":"Session expired: unauthorized"}"#.write(to: bodyFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(AntigravityClient.read(now: now, agy: link, hasLogin: { true }), .failure(.expired(Provider.antigravity.expiredHint)))

        try #"{"status":"ERROR","error":"HTTP 429 rate limit exceeded"}"#.write(to: bodyFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(AntigravityClient.read(now: now, agy: link, hasLogin: { true }), .failure(.rateLimited(until: nil)))

        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: oldBin)
        let downgraded = AntigravityClient.read(now: now, agy: link, hasLogin: { true })
        guard case .failure(.notEntitled) = downgraded else { return XCTFail("Symlink upgrade/downgrade must recheck version, got \(downgraded)") }
    }

    func testAntigravityRechecksUnsupportedLauncherAfterInPlaceUpdate() throws {
        AntigravityClient.resetVersionCache()
        let folder = try makeFolder()
        let logFile = folder.appendingPathComponent("calls.log")
        let versionFile = folder.appendingPathComponent("version.txt")
        let bodyFile = folder.appendingPathComponent("body.json")
        try String(decoding: fixture("agy-usage"), as: UTF8.self).write(to: bodyFile, atomically: true, encoding: .utf8)
        try "1.0.5".write(to: versionFile, atomically: true, encoding: .utf8)

        let launcher = folder.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        ver=$(cat "\(versionFile.path)")
        if [ "$1" = "--version" ]; then
          echo "version:$ver" >> "\(logFile.path)"
          echo "agy $ver"
          exit 0
        fi
        echo "usage" >> "\(logFile.path)"
        cat "\(bodyFile.path)"
        exit 0
        """
        try script.write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        let before = AntigravityClient.read(now: now, agy: launcher, hasLogin: { true })
        guard case .failure(.notEntitled) = before else {
            return XCTFail("Expected .notEntitled before update, got \(before)")
        }

        try "1.2.0".write(to: versionFile, atomically: true, encoding: .utf8)
        let after = AntigravityClient.read(now: now, agy: launcher, hasLogin: { true })
        XCTAssertEqual(try after.get().usedPercent, 14, accuracy: 0.001, "Updating agy behind an unchanged launcher must clear the update message")

        let cached = AntigravityClient.read(now: now, agy: launcher, hasLogin: { true })
        XCTAssertEqual(try cached.get().usedPercent, 14, accuracy: 0.001)

        let lines = try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.filter { $0 == "version:1.0.5" }.count, 1)
        XCTAssertEqual(lines.filter { $0 == "version:1.2.0" }.count, 1, "Supported version remains cached for the launcher stamp")
        XCTAssertEqual(lines.filter { $0 == "usage" }.count, 2)
    }

    @MainActor
    func testEveryProviderHasADescriptorAndAMacClient() {
        let clients = Set(QuotaStore.defaultClients.map(\.provider))
        XCTAssertEqual(clients, Set(Provider.allCases))
        XCTAssertEqual(Provider.allCases.count, 19)
        for provider in Provider.allCases where provider.access == .codingPlanKey {
            XCTAssertNil(provider.login, "\(provider) connects with a key")
            XCTAssertEqual(provider.category, .subscription)
        }
    }
}
