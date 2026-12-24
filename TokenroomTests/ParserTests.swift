import XCTest
@testable import Tokenroom

final class ParserTests: XCTestCase {
    func testGrokCreditsPercentAndOnDemand() throws {
        let snapshot = try GrokParser.snapshot(from: fixture("grok-credits"))
        XCTAssertEqual(snapshot.usedPercent, 42.5, accuracy: 0.01)
        XCTAssertEqual(snapshot.primaryTitle, "Weekly")
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.windows[1].title, "Extra")
        XCTAssertEqual(snapshot.windows[1].usedPercent, 5, accuracy: 0.01)
        XCTAssertNotNil(snapshot.resetsAt)
    }

    func testGrokMissingPercentIsZeroOnWeeklyPeriod() throws {
        let snapshot = try GrokParser.snapshot(from: fixture("grok-credits-zero"))
        XCTAssertEqual(snapshot.usedPercent, 0, accuracy: 0.01)
        XCTAssertEqual(snapshot.primaryTitle, "Weekly")
        XCTAssertEqual(snapshot.windows.count, 1)
    }

    func testGrokMalformedPercentThrowsParseInsteadOfZero() throws {
        let period = #""currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2026-09-09T06:37:39+00:00"}"#
        for bad in [
            #"{"config":{"creditUsagePercent":{"val":42},\#(period),"isUnifiedBillingUser":true}}"#,
            #"{"config":{"creditUsagePercent":"unknown",\#(period),"isUnifiedBillingUser":true}}"#,
            #"{"config":{"creditUsagePercent":"NaN",\#(period),"isUnifiedBillingUser":true}}"#,
            #"{"config":{"used":"unknown","monthlyLimit":100,\#(period),"isUnifiedBillingUser":true}}"#,
        ] {
            XCTAssertThrowsError(try GrokParser.snapshot(from: json(bad)), bad) { error in
                XCTAssertEqual(error as? ProviderError, .parse)
            }
        }
        let nullPercent = try GrokParser.snapshot(from: json(#"{"config":{"creditUsagePercent":null,\#(period),"isUnifiedBillingUser":true}}"#))
        XCTAssertEqual(nullPercent.usedPercent, 0, accuracy: 0.01)
    }

    func testGrokAcceptsZeroEmptyMissingAndNullAmountsWhileRejectingMalformedValues() throws {
        let weeklyPeriod = #""currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2027-01-20T00:00:00Z"}"#
        let monthlyPeriod = #""currentPeriod":{"type":"USAGE_PERIOD_TYPE_MONTHLY","end":"2027-01-20T00:00:00Z"}"#
        for validZero in [
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"monthlyLimit":{"val":0},"used":{"val":0}}}"#,
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"used":{}}}"#,
            #"{"config":{\#(monthlyPeriod),"monthlyLimit":{"val":15000},"used":{}}}"#,
            #"{"config":{"monthlyLimit":{"val":15000},"used":{}}}"#,
            #"{"config":{\#(monthlyPeriod),"monthlyLimit":{"val":15000},"used":null}}"#,
            #"{"config":{\#(monthlyPeriod),"monthlyLimit":{"val":15000}}}"#,
            #"{"config":{\#(weeklyPeriod),"monthlyLimit":{},"used":{}}}"#,
            #"{"config":{\#(weeklyPeriod),"monthlyLimit":{"val":null},"used":{"val":null}}}"#,
            #"{"config":{\#(weeklyPeriod),"monthlyLimit":0,"used":0}}"#,
            #"{"config":{\#(weeklyPeriod),"creditUsagePercent":0}}"#,
            #"{"config":{\#(weeklyPeriod),"creditUsagePercent":"0"}}"#,
            #"{"config":{\#(weeklyPeriod),"creditUsagePercent":null,"used":null,"monthlyLimit":null}}"#,
            #"{"config":{"monthlyLimit":{"val":15000},"used":{"val":0}}}"#,
        ] {
            let snapshot = try GrokParser.snapshot(from: json(validZero))
            XCTAssertEqual(snapshot.usedPercent, 0, accuracy: 0.01, validZero)
        }

        let ratio = try GrokParser.snapshot(from: json(#"{"config":{"monthlyLimit":{"val":15000},"used":{"val":3000}}}"#))
        XCTAssertEqual(ratio.usedPercent, 20, accuracy: 0.01)

        for bad in [
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"used":{"val":"unknown"},"monthlyLimit":{"val":15000}}}"#,
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"used":{"val":"NaN"},"monthlyLimit":{"val":15000}}}"#,
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"used":{"cents":500},"monthlyLimit":{"val":15000}}}"#,
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"used":true,"monthlyLimit":{"val":15000}}}"#,
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"monthlyLimit":{"val":"bad"},"used":{"val":0}}}"#,
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"monthlyLimit":"Infinity","used":0}}"#,
            #"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"monthlyLimit":{"limit":15000},"used":{"val":0}}}"#,
            #"{"config":{"monthlyLimit":{},"used":{}}}"#,
        ] {
            XCTAssertThrowsError(try GrokParser.snapshot(from: json(bad)), bad) { error in
                XCTAssertEqual(error as? ProviderError, .parse, bad)
            }
        }
    }

    func testGrokChangedResponseThrowsParseInsteadOfZeroWhileKeepingZeroValid() throws {
        let weeklyPeriod = #""currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2027-01-20T00:00:00Z"}"#
        for changed in [
            #"{"config":{\#(weeklyPeriod),"used":{"val":9000}}}"#,
            #"{"config":{\#(weeklyPeriod),"used":9000}}"#,
            #"{"config":{\#(weeklyPeriod),"used":{"val":9000},"monthlyLimit":{}}}"#,
            #"{"config":{\#(weeklyPeriod),"used":{"val":9000},"monthlyLimit":{"val":0}}}"#,
            #"{"config":{\#(weeklyPeriod),"used":{"val":9000},"monthlyLimit":{"val":null}}}"#,
            #"{"config":{\#(weeklyPeriod),"usedCredits":{"val":9000},"monthlyLimit":{"val":15000}}}"#,
            #"{"config":{\#(weeklyPeriod),"creditsUsed":9000,"monthlyLimit":{"val":15000}}}"#,
            #"{"config":{\#(weeklyPeriod),"usagePercent":42}}"#,
            #"{"config":{\#(weeklyPeriod),"creditUsagePct":42}}"#,
            #"{"config":{"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2027-01-20T00:00:00Z","usagePercent":42}}}"#,
            #"{"config":{\#(weeklyPeriod),"used":{"val":-100},"monthlyLimit":{"val":15000}}}"#,
        ] {
            XCTAssertThrowsError(try GrokParser.snapshot(from: json(changed)), changed) { error in
                XCTAssertEqual(error as? ProviderError, .parse, changed)
            }
        }

        let validWithUnrelatedMetadata = try GrokParser.snapshot(from: json(#"{"config":{\#(weeklyPeriod),"isUnifiedBillingUser":true,"enableUsageAlerts":true,"planTier":"pro"}}"#))
        XCTAssertEqual(validWithUnrelatedMetadata.usedPercent, 0, accuracy: 0.01)
    }

    func testGrokAtZeroUseSurvivesNewFieldsAndRefusesOnlyEvidenceOfUse() throws {
        func reading(_ field: String, inPeriod: Bool = false) throws -> QuotaSnapshot {
            let period = #""type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-09-20T00:00:00Z","end":"2026-09-27T00:00:00Z""#
            let config = #""onDemandCap":{"val":0},"onDemandUsed":{"val":0},"isUnifiedBillingUser":true,"prepaidBalance":{"val":0}"#
            return try GrokParser.snapshot(from: json(inPeriod
                ? #"{"config":{"currentPeriod":{\#(period),\#(field)},\#(config)}}"#
                : #"{"config":{"currentPeriod":{\#(period)},\#(config),\#(field)}}"#))
        }
        for harmless in [
            #""productUsage":[]"#, #""productUsage":[{"product":"build","usagePercent":0}]"#, #""usageResetsAt":"2026-09-27T00:00:00Z""#,
            #""usageResetAt":1790467200"#, #""usageUrl":"https://example.com/usage""#, #""remainingResets":0"#, #""remainingResets":2"#,
            #""onDemandUsedPercent":0"#, #""expirationDate":"2027-01-01T00:00:00Z""#, #""expirationRatioless":3"#, #""pausedUntil":"""#, #""pausedUntil":1790467200"#,
            #""usageTier":"heavy""#, #""usageAlertPercent":80"#, #""usage_alert_thresholds":80"#, #""usageLimit":{"val":15000}"#,
            #""creditsUsed":{"val":0}"#, #""creditsUsed":{}"#, #""usageEnabled":true"#,
        ] {
            for inPeriod in [false, true] {
                XCTAssertEqual(try? reading(harmless, inPeriod: inPeriod).usedPercent, 0, "\(harmless) in period \(inPeriod)")
            }
        }
        for use in [
            #""usagePercent":42"#, #""usage_percent":"42""#, #""USAGE_PCT":42"#, #""creditsUsed":{"val":9000}"#, #""planUtilization":0.4"#,
            #""spentCredits":12"#, #""consumedRatio":0.9"#, #""quotaUsed":1"#, #""productUsage":[{"product":"build","usagePercent":42}]"#,
        ] {
            for inPeriod in [false, true] {
                XCTAssertThrowsError(try reading(use, inPeriod: inPeriod), "\(use) in period \(inPeriod)") { error in
                    XCTAssertEqual(error as? ProviderError, .parse, use)
                }
            }
        }
    }

    func testClaudeAndJSONFlexAcceptZeroEmptyMissingAndNullShapes() throws {
        let allNulls = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":0,"resets_at":null},"five_hour":null,"limits":null,"cedar_ember":null,"extra_usage":null}"#))
        XCTAssertEqual(allNulls.usedPercent, 0, accuracy: 0.01)
        XCTAssertEqual(allNulls.windows.map(\.id), ["weekly"])
        XCTAssertNil(allNulls.banked)
        XCTAssertNil(allNulls.extra)

        let emptyCollections = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":"0"},"five_hour":{},"limits":[],"cedar_ember":{"eligible":true,"grants":[]},"extra_usage":{"is_enabled":true,"monthly_limit":0,"used_credits":0}}"#))
        XCTAssertEqual(emptyCollections.usedPercent, 0, accuracy: 0.01)
        XCTAssertNil(emptyCollections.banked)
        XCTAssertNil(emptyCollections.extra)

        let zeroExtra = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":0},"cedar_ember":{"eligible":true,"grants":[{"resets_left":0},{"resets_left":null}]},"extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":0,"decimal_places":null,"currency":null}}"#))
        XCTAssertNil(zeroExtra.banked)
        XCTAssertEqual(zeroExtra.extra?.amount, QuotaAmount(used: 0, limit: 5000, remaining: 5000, unit: "usd"))

        let zeroDecimalPlaces = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":0},"extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":0,"decimal_places":0}}"#))
        XCTAssertEqual(zeroDecimalPlaces.extra?.amount, QuotaAmount(used: 0, limit: 5000, remaining: 5000, unit: "usd"))

        let disabledExtra = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":0},"extra_usage":{"is_enabled":false,"monthly_limit":5000,"used_credits":100}}"#))
        XCTAssertNil(disabledExtra.extra)

        XCTAssertEqual(JSONFlex.number(0), 0)
        XCTAssertEqual(JSONFlex.number("0"), 0)
        XCTAssertNil(JSONFlex.number(nil))
        XCTAssertNil(JSONFlex.number(NSNull()))
        XCTAssertNil(JSONFlex.number(""))
        XCTAssertEqual(JSONFlex.int(0), 0)
        XCTAssertEqual(JSONFlex.int("0"), 0)
        XCTAssertEqual(JSONFlex.int(0.0), 0)
        XCTAssertNil(JSONFlex.int(nil))
        XCTAssertNil(JSONFlex.int(NSNull()))
        XCTAssertNil(JSONFlex.int(""))
        XCTAssertNil(JSONFlex.date(0))
        XCTAssertNil(JSONFlex.date("0"))
        XCTAssertNil(JSONFlex.date(""))
        XCTAssertNil(JSONFlex.date(NSNull()))
        XCTAssertNil(JSONFlex.date(nil))
    }

    func testClaudeWeeklyAndSession() throws {
        let snapshot = try ClaudeParser.snapshot(from: fixture("claude-usage"))
        XCTAssertEqual(snapshot.usedPercent, 71, accuracy: 0.01)
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.windows[1].kind, .session)
        XCTAssertEqual(snapshot.windows[1].usedPercent, 18, accuracy: 0.01)
        XCTAssertEqual(snapshot.primaryTitle, "Weekly")
    }

    func testOpenAIPrimaryWeeklyWhenSecondaryMissing() throws {
        let snapshot = try OpenAIParser.snapshot(from: fixture("openai-weekly-primary"))
        XCTAssertEqual(snapshot.usedPercent, 91, accuracy: 0.01)
        XCTAssertEqual(snapshot.primaryTitle, "Weekly")
        XCTAssertEqual(snapshot.windows.count, 1)
    }

    func testOpenAISecondaryIsWeeklyAndPrimaryIsSession() throws {
        let snapshot = try OpenAIParser.snapshot(from: fixture("openai-secondary-weekly"))
        XCTAssertEqual(snapshot.usedPercent, 18, accuracy: 0.01)
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.windows[0].title, "Weekly")
        XCTAssertEqual(snapshot.windows[1].kind, .session)
        XCTAssertEqual(snapshot.windows[1].usedPercent, 40, accuracy: 0.01)
    }

    func testCodexIgnoresInvalidResetCountsWithoutLosingUsage() throws {
        func snapshot(_ counts: String) throws -> QuotaSnapshot {
            try OpenAIParser.snapshot(from: json(#"{"rate_limit":{"primary_window":{"used_percent":37,"limit_window_seconds":604800}},"rate_limit_reset_credits":{\#(counts)}}"#))
        }
        for value in ["1e30", #""Infinity""#, "0.5", "-1", "0", "true", #""bad""#] {
            let result = try snapshot(#""applicable_available_count":\#(value),"available_count":4"#)
            XCTAssertNil(result.banked, value)
            XCTAssertEqual(result.usedPercent, 37)
        }
        XCTAssertNil(try snapshot(#""available_count":"1e30""#).banked)
        XCTAssertEqual(try snapshot(#""available_count":"3""#).banked?.available, 3)
        XCTAssertEqual(try snapshot(#""applicable_available_count":null,"available_count":2"#).banked?.available, 2)
    }

    func testCodexReviewCanLeadWhenTheMainSessionIsInactive() throws {
        let main = #"{"primary_window":{"used_percent":95,"limit_window_seconds":18000,"is_active":false}}"#
        let data = json(#"{"rate_limit":\#(main),"code_review_rate_limit":{"primary_window":{"used_percent":12,"limit_window_seconds":604800,"reset_at":1800500000}}}"#)
        let snapshot = try OpenAIParser.snapshot(from: data)
        XCTAssertEqual(snapshot.windows.map(\.id), ["code-review"])
        XCTAssertEqual(snapshot.primaryTitle, "Code review")
        XCTAssertEqual(snapshot.usedPercent, 12)
        XCTAssertEqual(snapshot.resetsAt, Date(timeIntervalSince1970: 1_800_500_000))
        XCTAssertThrowsError(try OpenAIParser.snapshot(from: json(#"{"rate_limit":\#(main)}"#))) {
            XCTAssertEqual($0 as? ProviderError, .noActiveLimit)
        }
        let cached = try OpenAIParser.snapshot(from: json(#"{"rate_limit":{"primary_window":{"used_percent":95,"limit_window_seconds":18000}}}"#))
        let phone = RelayProvider(provider: .openai, status: .live(cached), checkedAt: cached.fetchedAt)
        let inactive = phone.retainingAfterFailure(.noActiveLimit, at: cached.fetchedAt)
        XCTAssertFalse(inactive.isLive)
        XCTAssertFalse(inactive.retainingAfterFailure(.parse, at: cached.fetchedAt).isLive)
        let status = ProviderStatus.failure(.noActiveLimit, cached: cached, lastChecked: cached.fetchedAt, now: cached.fetchedAt)
        XCTAssertEqual(status, .stale(cached))
        XCTAssertEqual(ProviderStatus.failure(.parse, previous: status, lastChecked: cached.fetchedAt, now: cached.fetchedAt), .stale(cached))
        let reading = RelayProvider(provider: .openai, status: status, checkedAt: cached.fetchedAt)
        XCTAssertFalse(reading.isDisconnected)
        XCTAssertFalse(reading.isLive)
        XCTAssertEqual(reading.windows.first?.id, "session")
        let zero = #"{"used_percent":0,"limit_window_seconds":18000,"reset_at":0}"#
        for slot in ["primary_window", "secondary_window"] {
            XCTAssertThrowsError(try OpenAIParser.snapshot(from: json(#"{"rate_limit":{"\#(slot)":\#(zero)}}"#))) {
                XCTAssertEqual($0 as? ProviderError, .noActiveLimit)
            }
        }
        XCTAssertThrowsError(try OpenAIParser.snapshot(from: json("{}"))) {
            XCTAssertEqual($0 as? ProviderError, .parse)
        }
    }

    func testCodexNamedLimitKeepsWeeklyAndSessionReadingsSeparate() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week = #"{"used_percent":10,"limit_window_seconds":604800,"reset_at":1800500000}"#
        let session = #"{"used_percent":100,"limit_window_seconds":18000,"reset_at":1800010000}"#
        func snapshot(_ primary: String, _ secondary: String) throws -> QuotaSnapshot {
            let data = json(#"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[{"limit_name":"Spark","rate_limit":{"primary_window":\#(primary),"secondary_window":\#(secondary)}}]}"#)
            return try OpenAIParser.snapshot(from: data, fetchedAt: now)
        }
        let both = try snapshot(session, week)
        XCTAssertEqual(both, try snapshot(week, session))
        XCTAssertEqual(both.windows.map(\.id), ["weekly", "extra-spark-weekly", "extra-spark"])
        XCTAssertEqual(both.windows.map(\.displayTitle), ["Weekly", "Spark", "Spark 5-hour"])
        XCTAssertEqual(try snapshot(session, "null").windows.last, both.windows.last)
        XCTAssertEqual(try snapshot("null", week).windows.last, both.windows[1])
        let reading = RelayProvider(provider: .openai, status: .live(both), checkedAt: now)
        XCTAssertEqual(reading.leadWindow(now: now)?.id, "extra-spark")
    }

    func testCodexDoesNotInferASessionFromAnotherWindow() throws {
        for other in [
            #"{"used_percent":70,"limit_window_seconds":604800}"#,
            #"{"used_percent":24,"reset_at":1800500000}"#,
            #"{"used_percent":0,"limit_window_seconds":18000,"reset_at":0}"#,
            #"{"used_percent":12,"limit_window_seconds":18000,"reset_at":1800500000,"is_active":false}"#,
        ] {
            let data = json(#"{"rate_limit":{"primary_window":{"used_percent":38,"limit_window_seconds":604800},"secondary_window":\#(other)}}"#)
            let snapshot = try OpenAIParser.snapshot(from: data)
            XCTAssertEqual(snapshot.windows.map(\.id), ["weekly"], other)
            XCTAssertEqual(snapshot.usedPercent, 38)
        }
    }

    func testCodexActiveFiveHourWindowCanBeZeroInEitherSlot() throws {
        let week = #"{"used_percent":0,"limit_window_seconds":604800}"#
        for session in [
            #"{"used_percent":0,"limit_window_seconds":18000,"reset_at":1800018000}"#,
            #"{"used_percent":0,"limit_window_seconds":18000,"is_active":true}"#,
        ] {
            for (primary, secondary) in [(session, week), (week, session)] {
                let data = json(#"{"rate_limit":{"primary_window":\#(primary),"secondary_window":\#(secondary)}}"#)
                let snapshot = try OpenAIParser.snapshot(from: data)
                XCTAssertEqual(snapshot.windows.map(\.id), ["weekly", "session"])
                XCTAssertEqual(snapshot.windows.map(\.displayTitle), ["Weekly", "5-hour"])
                XCTAssertEqual(snapshot.windows.last?.usedPercent, 0)
            }
        }
    }

    func testCodexMissingDurationKeepsTheReadingWithoutClaimingFiveHours() throws {
        let data = json(#"{"rate_limit":{"primary_window":{"used_percent":43}},"code_review_rate_limit":{"primary_window":{"used_percent":8}}}"#)
        let snapshot = try OpenAIParser.snapshot(from: data)
        XCTAssertEqual(snapshot.usedPercent, 43)
        XCTAssertEqual(snapshot.windows.map(\.displayTitle), ["Usage", "Code review"])
        XCTAssertEqual(snapshot.windows.map(\.kind), [.pool, .pool])
    }

    func testCodexAcceptsAnActiveCountdownAndAnUntimedZero() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let data = json(#"{"rate_limit":{"primary_window":{"used_percent":0,"limit_window_seconds":18000,"reset_after_seconds":7200},"secondary_window":{"used_percent":42,"limit_window_seconds":604800}}}"#)
        let reading = try OpenAIParser.snapshot(from: data, fetchedAt: start)
        XCTAssertEqual(reading.windows.map(\.id), ["weekly", "session"])
        XCTAssertEqual(reading.windows.last?.resetsAt, start.addingTimeInterval(7200))
        let zero = try OpenAIParser.snapshot(from: json(#"{"rate_limit":{"primary_window":{"used_percent":0}}}"#))
        XCTAssertEqual(zero.windows.map(\.displayTitle), ["Usage"])
        XCTAssertEqual(zero.usedPercent, 0)
    }

    func testCodexLocalEventsOnlyUpdateMatchingAPIWindows() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let data = json(#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":12,"limit_window_seconds":18000}}}"#)
        let snapshot = try OpenAIParser.snapshot(from: data, fetchedAt: at)
        XCTAssertEqual(snapshot.windows.map(\.id), ["session"])
        func event(_ window: String) -> CodexSessionReading? {
            let line = json(#"{"timestamp":"\#(ISO8601DateFormatter().string(from: at.addingTimeInterval(30)))","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":\#(window)}}}"#)
            return CodexSessionReader.parse(line, account: "")
        }
        XCTAssertNil(event(#"{"window_minutes":300,"used_percent":0}"#))
        XCTAssertNil(event(#"{"window_minutes":300,"used_percent":40,"is_active":false}"#))
        let weekly = try XCTUnwrap(event(#"{"window_minutes":10080,"used_percent":70}"#))
        XCTAssertNil(weekly.merged(into: snapshot))
        let hourly = try XCTUnwrap(event(#"{"window_minutes":60,"used_percent":41}"#))
        XCTAssertNil(hourly.merged(into: snapshot))
        let session = try XCTUnwrap(event(#"{"window_minutes":300,"used_percent":18}"#))
        XCTAssertEqual(session.merged(into: snapshot)?.usedPercent, 18)
        let weeklyOnly = try OpenAIParser.snapshot(from: json(#"{"rate_limit":{"primary_window":{"used_percent":35,"limit_window_seconds":604800}}}"#), fetchedAt: at)
        XCTAssertNil(session.merged(into: weeklyOnly))
    }

    func testCursorUsesMaxPoolAndLabelsCycle() throws {
        let snapshot = try CursorParser.snapshot(from: fixture("cursor-usage"))
        XCTAssertEqual(snapshot.usedPercent, 55, accuracy: 0.01)
        XCTAssertEqual(snapshot.primaryTitle, "This cycle")
        XCTAssertEqual(snapshot.windows.map(\.title), ["This cycle", "Cursor Models", "Other Models"])
        XCTAssertNotNil(snapshot.resetsAt)
    }

    func testCursorWeeklySeatSurvivesDSTAndTimestampJitter() throws {
        let startMs: Int64 = 1_790_000_000_000
        let weekSeconds: [Int64] = [
            6 * 86_400 + 23 * 3_600,
            7 * 86_400 + 3_600,
            7 * 86_400 - 1,
            7 * 86_400 + 2,
        ]
        for seconds in weekSeconds {
            let endMs = startMs + seconds * 1000
            let body = json(#"{"billingCycleStart":"\#(startMs)","billingCycleEnd":"\#(endMs)","planUsage":{"autoPercentUsed":80,"apiPercentUsed":90,"totalPercentUsed":22}}"#)
            let snapshot = try CursorParser.snapshot(from: body)
            XCTAssertEqual(snapshot.windows.map(\.id), ["weekly"], "duration \(seconds)s")
            XCTAssertEqual(snapshot.windows.first?.kind, .weekly, "duration \(seconds)s")
            XCTAssertEqual(snapshot.usedPercent, 22, accuracy: 0.001, "duration \(seconds)s")
        }

        let monthEndMs = startMs + 28 * 86_400 * 1000
        let monthBody = json(#"{"billingCycleStart":"\#(startMs)","billingCycleEnd":"\#(monthEndMs)","planUsage":{"autoPercentUsed":40,"apiPercentUsed":55,"totalPercentUsed":22}}"#)
        let monthly = try CursorParser.snapshot(from: monthBody)
        XCTAssertEqual(monthly.windows.first?.id, "cycle")
        XCTAssertEqual(monthly.windows.first?.kind, .billingCycle)
        XCTAssertEqual(monthly.usedPercent, 55, accuracy: 0.001)
    }

    func testClaudeAndOpenAIDynamicWindowIDsAreStableAcrossReorder() throws {
        let alpha = #"{"kind":"weekly_scoped","group":"model","percent":40,"resets_at":"2026-09-28T19:00:00+00:00","scope":{"model":{"display_name":"Fable"}},"is_active":true}"#
        let beta = #"{"kind":"weekly_scoped","group":"model","percent":65,"resets_at":"2026-09-28T19:00:00+00:00","scope":{"model":{"display_name":"Opus Max"}},"is_active":true}"#
        let claudeAB = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":71},"limits":[\#(alpha),\#(beta)]}"#))
        let claudeBA = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":71},"limits":[\#(beta),\#(alpha)]}"#))
        XCTAssertEqual(claudeAB.windows.map(\.id), ["weekly", "limit-fable", "limit-opus-max"])
        XCTAssertEqual(claudeBA.windows.map(\.id), ["weekly", "limit-opus-max", "limit-fable"])
        XCTAssertTrue(claudeAB.windows.dropFirst().allSatisfy { $0.id.hasPrefix("limit-") })

        let week = #"{"used_percent":10,"limit_window_seconds":604800,"reset_at":1800500000}"#
        let spark = #"{"limit_name":"GPT-5.3-Codex-Spark","rate_limit":{"primary_window":{"used_percent":45,"limit_window_seconds":18000,"reset_at":1800010000},"secondary_window":{"used_percent":20,"limit_window_seconds":604800,"reset_at":1800500000}}}"#
        let heavy = #"{"limit_name":"Heavy Pro","rate_limit":{"primary_window":{"used_percent":30,"limit_window_seconds":18000,"reset_at":1800010000}}}"#
        let openAB = try OpenAIParser.snapshot(from: json(#"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(spark),\#(heavy)]}"#))
        let openBA = try OpenAIParser.snapshot(from: json(#"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(heavy),\#(spark)]}"#))
        XCTAssertEqual(openAB.windows.map(\.id), ["weekly", "extra-gpt-5-3-codex-spark-weekly", "extra-gpt-5-3-codex-spark", "extra-heavy-pro"])
        XCTAssertEqual(openBA.windows.map(\.id), ["weekly", "extra-heavy-pro", "extra-gpt-5-3-codex-spark-weekly", "extra-gpt-5-3-codex-spark"])
        XCTAssertTrue(openAB.windows.dropFirst().allSatisfy { $0.id.hasPrefix("extra-") })
    }

    func testCodexDuplicateOrUnnamedExtraLimitsKeepStableIDsAcrossThreshold() throws {
        let week = #"{"used_percent":10,"limit_window_seconds":604800,"reset_at":1800500000}"#
        func extra(name: String?, weekly: Double?, session: Double? = nil) -> String {
            var parts: [String] = []
            if let name { parts.append(#""limit_name":"\#(name)""#) }
            var windows: [String] = []
            if let session {
                windows.append(#""primary_window":{"used_percent":\#(session),"limit_window_seconds":18000,"reset_at":1800010000}"#)
            }
            if let weekly {
                windows.append(#""secondary_window":{"used_percent":\#(weekly),"limit_window_seconds":604800,"reset_at":1800500000}"#)
            }
            parts.append(#""rate_limit":{\#(windows.joined(separator: ","))}"#)
            return "{\(parts.joined(separator: ","))}"
        }

        let unnamedBefore = try OpenAIParser.snapshot(from: json(
            #"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(extra(name: nil, weekly: 0)),\#(extra(name: nil, weekly: 95))]}"#
        ))
        let unnamedAfter = try OpenAIParser.snapshot(from: json(
            #"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(extra(name: nil, weekly: 5)),\#(extra(name: nil, weekly: 95))]}"#
        ))
        XCTAssertEqual(unnamedBefore.windows.map(\.id), ["weekly", "extra-extra-2-weekly"])
        XCTAssertEqual(unnamedAfter.windows.map(\.id), ["weekly", "extra-extra-weekly", "extra-extra-2-weekly"])
        XCTAssertEqual(unnamedBefore.windows.first { $0.id == "extra-extra-2-weekly" }?.usedPercent, 95)
        XCTAssertEqual(unnamedAfter.windows.first { $0.id == "extra-extra-2-weekly" }?.usedPercent, 95)

        let duplicateBefore = try OpenAIParser.snapshot(from: json(
            #"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(extra(name: "Model X", weekly: 0, session: 50)),\#(extra(name: "Model X", weekly: 95))]}"#
        ))
        let duplicateAfter = try OpenAIParser.snapshot(from: json(
            #"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(extra(name: "Model X", weekly: 20, session: 50)),\#(extra(name: "Model X", weekly: 95))]}"#
        ))
        XCTAssertEqual(duplicateBefore.windows.map(\.id), ["weekly", "extra-model-x", "extra-model-x-2-weekly"])
        XCTAssertEqual(duplicateAfter.windows.map(\.id), ["weekly", "extra-model-x-weekly", "extra-model-x", "extra-model-x-2-weekly"])

        let weeklyNameBefore = try OpenAIParser.snapshot(from: json(
            #"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(extra(name: "Foo", weekly: 0)),\#(extra(name: "Foo Weekly", weekly: nil, session: 80))]}"#
        ))
        let weeklyNameAfter = try OpenAIParser.snapshot(from: json(
            #"{"rate_limit":{"primary_window":\#(week)},"additional_rate_limits":[\#(extra(name: "Foo", weekly: 12)),\#(extra(name: "Foo Weekly", weekly: nil, session: 80))]}"#
        ))
        XCTAssertEqual(weeklyNameBefore.windows.map(\.id), ["weekly", "extra-foo-weekly-2"])
        XCTAssertEqual(weeklyNameAfter.windows.map(\.id), ["weekly", "extra-foo-weekly", "extra-foo-weekly-2"])
    }

    func testGrokBotWeeklyPercent() throws {
        let snapshot = try GrokBotParser.snapshot(from: fixture("grok-bot-usage"))
        XCTAssertEqual(snapshot.usedPercent, 8.708505, accuracy: 0.01)
        XCTAssertEqual(snapshot.primaryTitle, "Weekly")
        XCTAssertEqual(snapshot.provider, .grokBot)
        XCTAssertNotNil(snapshot.resetsAt)
        XCTAssertEqual(snapshot.planLabel, "SuperGrok Heavy")
        XCTAssertEqual(snapshot.windows.map(\.id), ["weekly"])
    }

    func testGrokBotOffPlanIsNotEntitled() {
        let data = Data(#"{"hasNonZeroIncludedLimit": false, "usagePercent": 0}"#.utf8)
        XCTAssertThrowsError(try GrokBotParser.snapshot(from: data)) { error in
            XCTAssertEqual(error as? ProviderError, .notEntitled("Grok Bot isn't on this Cursor plan."))
        }
    }

    func testFlatMeterDrawsExactlyTheReading() {
        XCTAssertNil(FlatMeter.runs(used: 0, pace: nil, width: 100).fill)
        XCTAssertNil(FlatMeter.runs(used: 0, pace: 0.5, width: 100).fill)
        XCTAssertNil(FlatMeter.runs(used: 0, pace: 0.5, width: 100).ahead)
        XCTAssertEqual(FlatMeter.runs(used: 1, pace: nil, width: 100).fill?.upperBound, 1)
        XCTAssertEqual(FlatMeter.runs(used: 1, pace: 0.5, width: 100).fill?.upperBound, 1)
        let ahead = FlatMeter.runs(used: 78, pace: 0.5, width: 100)
        XCTAssertEqual(ahead.fill?.upperBound, 50)
        XCTAssertEqual(ahead.ahead?.lowerBound, 50)
        XCTAssertEqual(ahead.ahead?.upperBound, 78)
        XCTAssertNil(FlatMeter.runs(used: 40, pace: 0.5, width: 100).ahead)
        XCTAssertNil(FlatMeter.runs(used: 40, pace: 0, width: 100).fill)
    }

    func testMeterFillLengthClipsAndDropsEmpty() {
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: 0, total: 200), 0)
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: 50, total: 200), 100)
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: 100, total: 200), 200)
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: -10, total: 200), 0)
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: 140, total: 200), 200)
        XCTAssertEqual(MeterLayout.usedFraction(25), 0.25, accuracy: 0.0001)
    }

    func testTheDrawnFillEndsAtTheFraction() {
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: 0.5, total: 200), 1, accuracy: 0.001)
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: 2, total: 200), 4, accuracy: 0.001)
        XCTAssertEqual(MeterLayout.fillLength(usedPercent: 99.5, total: 200), 199, accuracy: 0.001)
    }

    func testCursorTokenFromTempDatabase() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try makeCursorDatabase(in: folder, token: "tok-test-cursor")

        let previous = ProcessInfo.processInfo.environment["TOKENROOM_CURSOR_DB"]
        defer {
            if let previous {
                setenv("TOKENROOM_CURSOR_DB", previous, 1)
            } else {
                unsetenv("TOKENROOM_CURSOR_DB")
            }
            CredentialReaders.invalidateCaches()
        }
        setenv("TOKENROOM_CURSOR_DB", db.path, 1)
        CredentialReaders.invalidateCaches()
        XCTAssertEqual(try CredentialReaders.cursorAccessToken(keychain: { _ in nil }, usesCache: false), "tok-test-cursor", "TOKENROOM_CURSOR_DB points at the database")
        XCTAssertNotNil(CredentialReaders.sessionStamp(.cursor))
        XCTAssertNotNil(CredentialReaders.sessionStamp(.grokBot))
    }

    func testCursorKeychainTokenWinsOverTheDatabase() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try makeCursorDatabase(in: folder, token: "tok-test-database")

        var asked: [String] = []
        let token = try CredentialReaders.cursorAccessToken(keychain: { service in
            asked.append(service)
            return "tok-test-keychain"
        }, database: db, usesCache: false)
        XCTAssertEqual(token, "tok-test-keychain")
        XCTAssertEqual(asked, [CredentialReaders.cursorKeychainService])

        XCTAssertEqual(try CredentialReaders.cursorAccessToken(keychain: { _ in nil }, database: db, usesCache: false), "tok-test-database")
        XCTAssertEqual(try CredentialReaders.cursorAccessToken(keychain: { _ in "" }, database: db, usesCache: false), "tok-test-database", "An empty Keychain item doesn't count")
        XCTAssertThrowsError(try CredentialReaders.cursorAccessToken(keychain: { _ in nil }, database: folder.appendingPathComponent("missing.vscdb"), usesCache: false)) { error in
            XCTAssertEqual(error as? ProviderError, .signedOut(Provider.cursor.signInHint))
        }
    }

    private func makeCursorDatabase(in folder: URL, token: String) throws -> URL {
        let db = folder.appendingPathComponent("state.vscdb")
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [
            db.path,
            "CREATE TABLE ItemTable (key TEXT, value TEXT); INSERT INTO ItemTable VALUES ('cursorAuth/accessToken', '\(token)');",
        ]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0)
        return db
    }

    func testMenuBarTooltipNamesEveryReading() {
        let four = [
            MenuMeter(provider: .grok, valueText: "42", usedPercent: 42, isStale: false, isPlaceholder: false),
            MenuMeter(provider: .claude, valueText: "71", usedPercent: 71, isStale: false, isPlaceholder: false),
            MenuMeter(provider: .openai, valueText: "18", usedPercent: 18, isStale: false, isPlaceholder: false),
            MenuMeter(provider: .cursor, valueText: "55", usedPercent: 55, isStale: false, isPlaceholder: false),
        ]
        XCTAssertEqual(
            MenuBarLayout.tooltip(for: four),
            "Grok Build 42% used\nClaude 71% used\nOpenAI 18% used\nCursor 55% used"
        )
    }

    func testClaudeTokenJSON() throws {
        let json = """
        {"mcpOAuth":{},"claudeAiOauth":{"accessToken":"tok-123","refreshToken":"r","expiresAt":1}}
        """
        XCTAssertEqual(try CredentialReaders.parseClaudeAuth(json, account: "tester", service: "svc").accessToken, "tok-123")
    }

    func testClaudePartitionListReadsTheHexPlist() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>Partitions</key><array><string>teamid:EXAMPLE</string><string>apple-tool:</string></array></dict></plist>
        """
        let hex = xml.utf8.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(
            CredentialReaders.partitions(inACLDescription: hex),
            ["teamid:EXAMPLE", "apple-tool:"]
        )
        XCTAssertEqual(CredentialReaders.partitions(inACLDescription: "not a plist"), [])
        XCTAssertTrue(CredentialReaders.isSecurityToolPartition("apple-tool:"))
        XCTAssertFalse(CredentialReaders.isSecurityToolPartition("teamid:EXAMPLE"))
        XCTAssertTrue(CredentialReaders.ClaudeKeyAccess(partitions: ["apple-tool:"], hasPartitionList: true).trustsSecurityTool)
        XCTAssertTrue(CredentialReaders.ClaudeKeyAccess(trustedPaths: ["/usr/bin/security"]).trustsSecurityTool)
        XCTAssertFalse(CredentialReaders.ClaudeKeyAccess(partitions: ["teamid:EXAMPLE"], hasPartitionList: true).trustsSecurityTool)
        XCTAssertFalse(
            CredentialReaders.ClaudeKeyAccess(
                partitions: ["teamid:EXAMPLE"],
                hasPartitionList: true,
                trustedPaths: ["/usr/bin/security"]
            ).trustsSecurityTool
        )
        var padded = Data("/usr/bin/security".utf8)
        padded.append(contentsOf: [0, 0])
        XCTAssertEqual(CredentialReaders.trustedApplicationPath(from: padded), "/usr/bin/security")
    }

    func testClaudeReadDoesNotUseSecItemForTheSecret() {
        var silentCalls = 0
        var securityCalls = 0
        let secret = CredentialReaders.readClaudeSecret(
            service: "Claude Code-credentials",
            account: "tester",
            access: { _ in
                CredentialReaders.ClaudeKeyAccess(
                    partitions: ["apple-tool:"],
                    hasPartitionList: true
                )
            },
            silent: { _, _ in
                silentCalls += 1
                return " {\"ok\":true} "
            },
            security: { _, _ in
                securityCalls += 1
                return .value(" {\"ok\":true} ")
            }
        )
        XCTAssertEqual(secret, CredentialReaders.ClaudeSecret(value: "{\"ok\":true}", account: "tester"))
        XCTAssertEqual(silentCalls, 0)
        XCTAssertEqual(securityCalls, 1)
        let auth = try? CredentialReaders.parseClaudeAuth(#"{"accessToken":"tok"}"#, account: secret?.account ?? "", service: "Claude Code-credentials")
        XCTAssertTrue(auth.map(CredentialReaders.claudeLoginCanBeRenewedInPlace) ?? false)
    }

    func testClaudeUpdateKeepsTheAccessListAndStaysOffTheArgumentsWhenItFits() {
        let update = CredentialReaders.claudeSecurityUpdate(service: "Claude Code-credentials", account: "tester", json: "{\"ok\":true}")
        XCTAssertEqual(update.arguments, ["-i"])
        let line = String(data: update.stdin ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(line.hasPrefix("add-generic-password -U "))
        XCTAssertTrue(line.contains("-s \"Claude Code-credentials\""))
        XCTAssertTrue(line.contains("-X 7b226f6b223a747275657d"))
        XCTAssertFalse(line.contains("-T"))
        XCTAssertFalse(update.arguments.contains("-T"))
        XCTAssertFalse(update.arguments.contains("-X"))
    }

    func testClaudeUpdateUsesArgumentsOnlyWhenTheLineWouldBeTruncated() {
        let json = String(repeating: "a", count: 3000)
        let update = CredentialReaders.claudeSecurityUpdate(service: "svc", account: "tester", json: json)
        XCTAssertNil(update.stdin)
        XCTAssertEqual(update.arguments.prefix(6), ["add-generic-password", "-U", "-a", "tester", "-s", "svc"])
        XCTAssertEqual(update.arguments[6], "-X")
        XCTAssertEqual(update.arguments[7], Data(json.utf8).map { String(format: "%02x", $0) }.joined())
        XCTAssertFalse(update.arguments.contains("-T"))
    }

    func testClaudeWriteRoundTripsWithoutReplacingTrustedApps() throws {
        let keychain = FileManager.default.temporaryDirectory.appendingPathComponent("tokenroom-claude-write-\(UUID().uuidString).keychain-db")
        let password = UUID().uuidString
        defer {
            _ = BlockingIO.runProcess(URL(fileURLWithPath: "/usr/bin/security"), arguments: ["delete-keychain", keychain.path])
            try? FileManager.default.removeItem(at: keychain)
        }
        let created = BlockingIO.runProcess(
            URL(fileURLWithPath: "/usr/bin/security"),
            arguments: ["create-keychain", "-p", password, keychain.path]
        )
        XCTAssertTrue(created.succeeded)
        XCTAssertTrue(BlockingIO.runProcess(
            URL(fileURLWithPath: "/usr/bin/security"),
            arguments: ["unlock-keychain", "-p", password, keychain.path]
        ).succeeded)
        XCTAssertTrue(BlockingIO.runProcess(
            URL(fileURLWithPath: "/usr/bin/security"),
            arguments: ["set-keychain-settings", keychain.path]
        ).succeeded)
        XCTAssertTrue(BlockingIO.runProcess(
            URL(fileURLWithPath: "/usr/bin/security"),
            arguments: [
                "add-generic-password", "-a", "tester", "-s", "svc", "-w", "first",
                "-T", "/usr/bin/security", "-T", "/bin/ls", keychain.path,
            ]
        ).succeeded)
        let json = #"{"note":"keep","n":"\#(String(repeating: "a", count: 3000))"}"#
        XCTAssertTrue(CredentialReaders.writeClaudeCredential(service: "svc", account: "tester", json: json, keychain: keychain.path))
        let update = CredentialReaders.claudeSecurityUpdate(service: "svc", account: "tester", json: json, keychain: keychain.path)
        XCTAssertNil(update.stdin, "A Claude-sized login does not go through the 4096-byte stdin line")
    }

    func testClaudeReadDoesNotAskWhenNothingTrustsTheCaller() {
        var silentCalls = 0
        var securityCalls = 0
        let secret = CredentialReaders.readClaudeSecret(
            service: "Claude Code-credentials",
            account: "tester",
            access: { _ in CredentialReaders.ClaudeKeyAccess(hasPartitionList: true) },
            silent: { _, _ in
                silentCalls += 1
                return "secret"
            },
            security: { _, _ in
                securityCalls += 1
                return .value("secret")
            }
        )
        XCTAssertNil(secret)
        XCTAssertEqual(silentCalls, 0)
        XCTAssertEqual(securityCalls, 0)
    }

    func testClaudeReadCallsSecurityOnceWhenOnlyThatToolIsTrusted() {
        var silentCalls = 0
        var accounts: [String?] = []
        let secret = CredentialReaders.readClaudeSecret(
            service: "Claude Code-credentials",
            account: "tester",
            access: { _ in CredentialReaders.ClaudeKeyAccess(partitions: ["apple-tool:"], hasPartitionList: true) },
            silent: { _, _ in
                silentCalls += 1
                return "should-not-read"
            },
            security: { _, account in
                accounts.append(account)
                return .unavailable
            }
        )
        XCTAssertNil(secret)
        XCTAssertEqual(silentCalls, 0)
        XCTAssertEqual(accounts, ["tester"])
    }

    func testClaudeReadRetriesSecurityOnlyWhenTheAccountIsMissing() {
        var accounts: [String?] = []
        let secret = CredentialReaders.readClaudeSecret(
            service: "Claude Code-credentials",
            account: "tester",
            access: { _ in CredentialReaders.ClaudeKeyAccess(trustedPaths: ["/usr/bin/security"]) },
            silent: { _, _ in "no" },
            security: { _, account in
                accounts.append(account)
                return account == nil ? .value("token") : .missing
            },
            itemAccount: { _ in "other.name" }
        )
        XCTAssertEqual(secret?.value, "token")
        XCTAssertEqual(accounts, ["tester", nil])
    }

    func testAClaudeItemFoundWithoutTheAccountKeepsItsOwnAccount() throws {
        var lookedUp: [String] = []
        let secret = try XCTUnwrap(CredentialReaders.readClaudeSecret(
            service: "Claude Code-credentials",
            account: "tester",
            access: { _ in CredentialReaders.ClaudeKeyAccess(partitions: ["apple-tool:"], hasPartitionList: true) },
            security: { _, account in account == nil ? .value(#"{"accessToken":"tok"}"#) : .missing },
            itemAccount: { service in
                lookedUp.append(service)
                return "other.name"
            }
        ))
        XCTAssertEqual(secret.account, "other.name")
        XCTAssertEqual(lookedUp, ["Claude Code-credentials"])
        let auth = try CredentialReaders.parseClaudeAuth(secret.value, account: secret.account ?? "", service: "Claude Code-credentials")
        XCTAssertEqual(auth.account, "other.name")
        XCTAssertTrue(CredentialReaders.claudeLoginCanBeRenewedInPlace(auth))

        var direct: [String] = []
        let found = CredentialReaders.readClaudeSecret(
            service: "Claude Code-credentials",
            account: "tester",
            access: { _ in CredentialReaders.ClaudeKeyAccess(partitions: ["apple-tool:"], hasPartitionList: true) },
            security: { _, _ in .value("token") },
            itemAccount: { service in
                direct.append(service)
                return nil
            }
        )
        XCTAssertEqual(found?.account, "tester")
        XCTAssertTrue(direct.isEmpty, "An item read under the account needs no lookup")
    }

    func testAClaudeItemWhoseAccountCantBeReadIsNotRenewedInPlace() throws {
        let secret = try XCTUnwrap(CredentialReaders.readClaudeSecret(
            service: "Claude Code-credentials",
            account: "tester",
            access: { _ in CredentialReaders.ClaudeKeyAccess(trustedPaths: ["/usr/bin/security"]) },
            security: { _, account in
                account == nil ? .value(#"{"claudeAiOauth":{"accessToken":"tok","refreshToken":"r","expiresAt":1}}"#) : .missing
            },
            itemAccount: { _ in nil }
        ))
        XCTAssertNil(secret.account)
        let auth = try CredentialReaders.parseClaudeAuth(secret.value, account: secret.account ?? "", service: "Claude Code-credentials")
        XCTAssertFalse(CredentialReaders.claudeLoginCanBeRenewedInPlace(auth))
        XCTAssertTrue(auth.canRefresh)
        XCTAssertFalse(auth.countsAsUsableSession(), "Expired, and not renewable here: Sign In runs a real login")
    }

    func testAClaudeItemIsReadByItsServiceAndAccount() throws {
        let trusted: (String) -> CredentialReaders.ClaudeKeyAccess = { _ in
            CredentialReaders.ClaudeKeyAccess(partitions: ["apple-tool:"], hasPartitionList: true)
        }
        var asked: [String?] = []
        let found = try CredentialReaders.claudeItem(
            service: "svc", account: "other.name", exists: { _, _ in true }, access: trusted,
            security: { _, account in
                asked.append(account)
                return .value(#"{"accessToken":"tok"}"#)
            }
        )
        XCTAssertEqual(found?.account, "other.name")
        XCTAssertEqual(found?.service, "svc")
        XCTAssertEqual(asked, ["other.name"])

        var readGone = false
        XCTAssertNil(try CredentialReaders.claudeItem(
            service: "svc", account: "other.name", exists: { _, _ in false }, access: trusted,
            security: { _, _ in
                readGone = true
                return .missing
            }
        ))
        XCTAssertFalse(readGone, "An item that isn't there isn't read")
        XCTAssertNil(try CredentialReaders.claudeItem(
            service: "svc", account: "other.name", exists: { _, _ in nil }, access: trusted, security: { _, _ in .missing }
        ))
        XCTAssertThrowsError(try CredentialReaders.claudeItem(
            service: "svc", account: "other.name", exists: { _, _ in true }, access: trusted, security: { _, _ in .unavailable }
        ))
        XCTAssertThrowsError(try CredentialReaders.claudeItem(
            service: "svc", account: "other.name", exists: { _, _ in true },
            access: { _ in CredentialReaders.ClaudeKeyAccess(hasPartitionList: true) }, security: { _, _ in .value("{}") }
        ), "Not trusted to read: left unread, and the grant waits")
        XCTAssertThrowsError(try CredentialReaders.claudeItem(
            service: "svc", account: "", exists: { _, _ in true }, access: trusted, security: { _, _ in .value("{}") }
        ))
    }

    func testAClaudeItemThatWontBeUsableIsToldApartFromOneNotReadableNow() {
        let trusted: (String) -> CredentialReaders.ClaudeKeyAccess = { _ in
            CredentialReaders.ClaudeKeyAccess(partitions: ["apple-tool:"], hasPartitionList: true, wasRead: true)
        }
        func outcome(
            access: @escaping (String) -> CredentialReaders.ClaudeKeyAccess = trusted,
            security: CredentialReaders.SecurityPasswordResult
        ) -> String {
            do {
                let found = try CredentialReaders.claudeItem(
                    service: "svc", account: "other.name", exists: { _, _ in true }, access: access, security: { _, _ in security }
                )
                return found == nil ? "missing" : "found"
            } catch let unusable as CredentialReaders.UnusableClaudeItem {
                return unusable == .untrusted ? "untrusted" : "not a login"
            } catch {
                return (error as? ProviderError) == .unreachable ? "not now" : "\(error)"
            }
        }

        XCTAssertEqual(outcome(security: .value(#"{"claudeAiOauth":{"accessToken":"tok"}}"#)), "found")
        XCTAssertEqual(outcome(security: .value(#"{"mcpOAuth":{"accessToken":"other"}}"#)), "not a login", "Not a Claude login")
        XCTAssertEqual(outcome(security: .value(#"{"claudeAiOauth":"#)), "not a login", "Not JSON")
        XCTAssertEqual(outcome(security: .unavailable), "not now")
        XCTAssertEqual(outcome(
            access: { _ in CredentialReaders.ClaudeKeyAccess(partitions: ["teamid:EXAMPLE"], hasPartitionList: true, wasRead: true) },
            security: .value(#"{"claudeAiOauth":{"accessToken":"tok"}}"#)
        ), "untrusted", "Its access list was read and doesn't trust the tool")
        XCTAssertEqual(outcome(
            access: { _ in CredentialReaders.ClaudeKeyAccess() },
            security: .value(#"{"claudeAiOauth":{"accessToken":"tok"}}"#)
        ), "not now", "Its access list couldn't be read (a locked Keychain, say)")
    }

    func testTheAccountAttributeIsReadFromSecurityOutput() {
        func output(_ acct: String) -> String {
            """
            keychain: "/tmp/test.keychain-db"
            class: "genp"
            attributes:
                0x00000007 <blob>="Claude Code-credentials"
                \(acct)
                "svce"<blob>="Claude Code-credentials"
            """
        }
        XCTAssertEqual(CredentialReaders.accountAttribute(inSecurityOutput: output(#""acct"<blob>="other.name""#)), "other.name")
        XCTAssertEqual(CredentialReaders.accountAttribute(inSecurityOutput: output(#""acct"<blob>="say "hi"""#)), #"say "hi""#)
        XCTAssertEqual(
            CredentialReaders.accountAttribute(inSecurityOutput: output(#""acct"<blob>=0xC39C6EC3AF636F6465  "\303\234n\303\257code""#)),
            "Ünïcode"
        )
        XCTAssertNil(CredentialReaders.accountAttribute(inSecurityOutput: output(#""acct"<blob>=<NULL>"#)))
        XCTAssertNil(CredentialReaders.accountAttribute(inSecurityOutput: "security: SecKeychainSearchCopyNext: The specified item could not be found"))
    }

    func testClaudeWriteUnderTheItemsOwnAccountUpdatesItInPlace() throws {
        let keychain = FileManager.default.temporaryDirectory.appendingPathComponent("tokenroom-claude-account-\(UUID().uuidString).keychain-db")
        let password = UUID().uuidString
        let security = URL(fileURLWithPath: "/usr/bin/security")
        defer {
            _ = BlockingIO.runProcess(security, arguments: ["delete-keychain", keychain.path])
            try? FileManager.default.removeItem(at: keychain)
        }
        XCTAssertTrue(BlockingIO.runProcess(security, arguments: ["create-keychain", "-p", password, keychain.path]).succeeded)
        XCTAssertTrue(BlockingIO.runProcess(security, arguments: ["unlock-keychain", "-p", password, keychain.path]).succeeded)
        XCTAssertTrue(BlockingIO.runProcess(security, arguments: ["set-keychain-settings", keychain.path]).succeeded)
        XCTAssertTrue(BlockingIO.runProcess(security, arguments: [
            "add-generic-password", "-a", "other.name", "-s", "svc", "-w", #"{"old":true}"#, "-T", "/usr/bin/security", keychain.path,
        ]).succeeded)
        func items() -> Int {
            let dump = BlockingIO.runProcess(security, arguments: ["dump-keychain", keychain.path])
            return String(decoding: dump.stdout, as: UTF8.self).components(separatedBy: #""svce"<blob>="svc""#).count - 1
        }

        let account = try XCTUnwrap(CredentialReaders.securityAccount(service: "svc", keychain: keychain.path))
        XCTAssertEqual(account, "other.name")
        XCTAssertTrue(CredentialReaders.writeClaudeCredential(service: "svc", account: account, json: #"{"new":true}"#, keychain: keychain.path))
        XCTAssertEqual(items(), 1, "Updated in place")

        XCTAssertTrue(CredentialReaders.writeClaudeCredential(service: "svc", account: "tester", json: #"{"stray":true}"#, keychain: keychain.path))
        XCTAssertEqual(items(), 2, "A guessed account adds an item, and the read-back reads that one")
        let original = BlockingIO.runProcess(security, arguments: ["find-generic-password", "-a", "other.name", "-s", "svc", "-w", keychain.path])
        XCTAssertEqual(String(decoding: original.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), #"{"new":true}"#)
    }

    func testClaudeRefreshTokenExpiry() throws {
        let nowMs = Date().timeIntervalSince1970 * 1000
        let live = """
        {"claudeAiOauth":{"accessToken":"tok","refreshToken":"r","expiresAt":\(nowMs + 3_600_000),"refreshTokenExpiresAt":\(nowMs + 7_200_000)}}
        """
        let liveAuth = try CredentialReaders.parseClaudeAuth(live, account: "test", service: "svc")
        XCTAssertFalse(liveAuth.isExpired)
        XCTAssertTrue(liveAuth.canRefresh)

        let deadRefresh = """
        {"claudeAiOauth":{"accessToken":"tok","refreshToken":"r","expiresAt":1,"refreshTokenExpiresAt":1}}
        """
        let deadAuth = try CredentialReaders.parseClaudeAuth(deadRefresh, account: "test", service: "svc")
        XCTAssertTrue(deadAuth.isExpired)
        XCTAssertFalse(deadAuth.canRefresh)
    }

    func testPercentTextKeepsTenthWhenItMatters() {
        XCTAssertEqual(TokenroomFormat.percentText(42), "42")
        XCTAssertEqual(TokenroomFormat.percentText(42.04), "42")
        XCTAssertEqual(TokenroomFormat.percentText(13.649571), "14")
        XCTAssertEqual(TokenroomFormat.percentText(8.708505), "9")
        XCTAssertEqual(TokenroomFormat.percentText(55.2), "55")
    }

    func testRelativeTime() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let later = now.addingTimeInterval(3 * 86_400 + 4 * 3600)
        XCTAssertEqual(RelativeTime.resets(later, now: now), "resets in 3d 4h")
        XCTAssertEqual(RelativeTime.ago(now.addingTimeInterval(-120), now: now), "2m ago")
    }

    private func fixture(_ name: String) -> Data {
        let url = Bundle(for: ParserTests.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle(for: ParserTests.self).url(forResource: name, withExtension: "json")
        if let url, let data = try? Data(contentsOf: url) {
            return data
        }
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).json")
        return try! Data(contentsOf: fallback)
    }
}

extension ParserTests {
    private func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    func testCursorCycleWithoutUsageNumbersIsNotZeroPercent() throws {
        let cycleOnly = json(#"{"billingCycleStart":"1787510035047","billingCycleEnd":"1790188435047","planUsage":{}}"#)
        XCTAssertThrowsError(try CursorParser.snapshot(from: cycleOnly)) { XCTAssertEqual($0 as? ProviderError, .parse) }
        XCTAssertThrowsError(try CursorParser.snapshot(from: json(#"{"billingCycleEnd":"1790188435047"}"#))) { XCTAssertEqual($0 as? ProviderError, .parse) }

        let explicitZero = try CursorParser.snapshot(from: json(#"{"billingCycleEnd":"1790188435047","planUsage":{"autoPercentUsed":0,"apiPercentUsed":0}}"#))
        XCTAssertEqual(explicitZero.usedPercent, 0)
        XCTAssertEqual(explicitZero.windows.map(\.id), ["cycle", "cursor-models", "other-models"])
        let spendOnly = try CursorParser.snapshot(from: json(#"{"billingCycleEnd":"1790188435047","planUsage":{"limit":2000,"includedSpend":500}}"#))
        XCTAssertEqual(spendOnly.usedPercent, 25, accuracy: 0.001)
    }

    func testClaudeWeekWithoutUtilizationIsNotZeroPercent() throws {
        let missing = json(#"{"seven_day":{"resets_at":"2026-09-05T19:00:00+00:00"},"five_hour":{"utilization":18,"resets_at":"2026-09-03T23:12:00+00:00"}}"#)
        XCTAssertThrowsError(try ClaudeParser.snapshot(from: missing)) { XCTAssertEqual($0 as? ProviderError, .parse) }
        let zero = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":0,"resets_at":"2026-09-05T19:00:00+00:00"}}"#))
        XCTAssertEqual(zero.usedPercent, 0)
        XCTAssertEqual(zero.windows.map(\.id), ["weekly"])
    }

    func testClaudeExtraUsageWithoutUsedCreditsIsLeftOut() throws {
        let missing = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":10},"extra_usage":{"is_enabled":true,"currency":"USD","decimal_places":2,"monthly_limit":5000}}"#))
        XCTAssertNil(missing.extra)
        let zero = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":10},"extra_usage":{"is_enabled":true,"currency":"USD","decimal_places":2,"monthly_limit":5000,"used_credits":0}}"#))
        XCTAssertEqual(zero.extra?.amount.used, 0)
        XCTAssertEqual(zero.extra?.amount.remaining ?? 0, 50, accuracy: 0.001)
    }

    func testGrokOnDemandCapWithoutSpendIsLeftOut() throws {
        let period = #""currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2026-09-09T06:37:39+00:00"}"#
        let missing = try GrokParser.snapshot(from: json(#"{"config":{"creditUsagePercent":10,\#(period),"onDemandCap":{"val":5000}}}"#))
        XCTAssertEqual(missing.windows.map(\.id), ["primary"])
        let zero = try GrokParser.snapshot(from: json(#"{"config":{"creditUsagePercent":10,\#(period),"onDemandCap":{"val":5000},"onDemandUsed":{"val":0}}}"#))
        XCTAssertEqual(zero.windows.map(\.id), ["primary", "on-demand"])
        XCTAssertEqual(zero.windows[1].usedPercent, 0)
    }

    func testGrokOnDemandSpendThatCantBeReadIsLeftOut() throws {
        let period = #""currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2026-09-09T06:37:39+00:00"}"#
        for used in [#"{"val":"unknown"}"#, #"{}"#, #""NaN""#, #"{"val":"Infinity"}"#] {
            let snapshot = try GrokParser.snapshot(from: json(#"{"config":{"creditUsagePercent":10,\#(period),"onDemandCap":{"val":5000},"onDemandUsed":\#(used)}}"#))
            XCTAssertEqual(snapshot.windows.map(\.id), ["primary"], used)
        }
        let stringZero = try GrokParser.snapshot(from: json(#"{"config":{"creditUsagePercent":10,\#(period),"onDemandCap":{"val":5000},"onDemandUsed":{"val":"0"}}}"#))
        XCTAssertEqual(stringZero.windows.map(\.id), ["primary", "on-demand"])
        XCTAssertEqual(stringZero.windows[1].usedPercent, 0)
    }

    func testJSONFlexAndPercentParsersRejectNonFiniteNumbers() throws {
        for bad in ["NaN", "Infinity", "-Infinity", "nan", "inf"] {
            XCTAssertNil(JSONFlex.number(bad), bad)
        }
        XCTAssertNil(JSONFlex.number(Double.nan))
        XCTAssertNil(JSONFlex.number(Double.infinity))
        XCTAssertNil(JSONFlex.number(-Double.infinity))

        for bad in ["NaN", "Infinity", "-Infinity"] {
            XCTAssertThrowsError(try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":"\#(bad)"}}"#)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
            XCTAssertThrowsError(try CursorParser.snapshot(from: json(#"{"billingCycleEnd":"1790188435047","planUsage":{"autoPercentUsed":"\#(bad)"}}"#)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
            XCTAssertThrowsError(try GrokBotParser.snapshot(from: json(#"{"hasNonZeroIncludedLimit":true,"usagePercent":"\#(bad)"}"#)), bad) {
                XCTAssertEqual($0 as? ProviderError, .parse)
            }
        }

        let badScale = try ClaudeParser.snapshot(from: json(#"{"seven_day":{"utilization":10},"extra_usage":{"is_enabled":true,"currency":"USD","decimal_places":-400,"monthly_limit":5000,"used_credits":100}}"#))
        XCTAssertNil(badScale.extra)
        XCTAssertNoThrow(try JSONEncoder().encode(badScale))
    }
}
