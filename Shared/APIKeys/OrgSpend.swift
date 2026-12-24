import Foundation

enum OrgSpend {
    static let reconciliationTTL: TimeInterval = 24 * 3600
    static let maxClosedDayEntries = 16

    struct Bucket: Sendable, Equatable {
        var start: Date?
        var total: Double
    }

    static func month(containing now: Date, calendar: Calendar = .gregorianUTC) -> (start: Date, end: Date) {
        let start = calendar.dateInterval(of: .month, for: now)!.start
        return (start, calendar.date(byAdding: .month, value: 1, to: start)!)
    }

    static func tailStart(for now: Date, calendar: Calendar = .gregorianUTC) -> Date {
        let monthStart = month(containing: now, calendar: calendar).start
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? monthStart
        return max(monthStart, yesterdayStart)
    }

    static func spendWindow(_ spend: Double, limit: Double? = nil, days: DailySpend? = nil, now: Date, calendar: Calendar = .gregorianUTC) -> QuotaWindow {
        let month = month(containing: now, calendar: calendar)
        let metered = (limit ?? 0) > 0
        return QuotaWindow(
            id: "spend-month",
            kind: .monthly,
            title: "This month",
            usedPercent: metered ? JSONFlex.clampPercent(spend / limit! * 100) : 0,
            resetsAt: month.end,
            startsAt: month.start,
            amount: QuotaAmount(used: spend, limit: metered ? limit : nil, unit: "usd"),
            metered: metered,
            days: days
        )
    }

    static func daily(_ buckets: [Bucket], monthStart: Date, now: Date) -> DailySpend? {
        guard !buckets.isEmpty, let today = DailySpend.day(of: now, from: monthStart) else { return nil }
        var totals: [Double] = []
        for bucket in buckets {
            guard let start = bucket.start, let day = DailySpend.day(of: start, from: monthStart) else { return nil }
            guard day <= today else {
                if bucket.total == 0 { continue }
                return nil
            }
            if day >= totals.count { totals += Array(repeating: 0, count: day + 1 - totals.count) }
            totals[day] += bucket.total
        }
        totals = totals.map(DailySpend.rounded)
        let closed = max(today - 1, 0)
        while totals.count > closed, totals.last == 0 { totals.removeLast() }
        if totals.count < closed { totals += Array(repeating: 0, count: closed - totals.count) }
        return totals.isEmpty ? nil : DailySpend(start: monthStart, totals: totals)
    }

    struct DatedPage {
        var buckets: [Bucket]
        var nextPage: String?
    }

    static func buckets(
        _ root: [String: Any],
        start: ([String: Any]) -> Date?,
        amount: ([String: Any]) -> Double?,
        scale: Double = 1
    ) throws -> [Bucket] {
        guard let rawBuckets = JSONFlex.array(root["data"]) else { throw ProviderError.parse }
        var parsed: [Bucket] = []
        parsed.reserveCapacity(rawBuckets.count)
        var running = 0.0
        for item in rawBuckets {
            guard let bucket = JSONFlex.dictionary(item) else { throw ProviderError.parse }
            guard let results = bucket["results"] else { throw ProviderError.parse }
            var bucketRaw = 0.0
            if !(results is NSNull) {
                guard let rows = JSONFlex.array(results) else { throw ProviderError.parse }
                for row in rows {
                    guard let result = JSONFlex.dictionary(row), let value = amount(result), value.isFinite else { throw ProviderError.parse }
                    bucketRaw += value
                }
            }
            let bucketTotal = bucketRaw / scale
            guard bucketTotal.isFinite else { throw ProviderError.parse }
            running += bucketTotal
            guard running.isFinite else { throw ProviderError.parse }
            parsed.append(Bucket(start: start(bucket), total: bucketTotal))
        }
        return parsed
    }

    static func nextPage(_ root: [String: Any]) throws -> String? {
        guard let raw = root["has_more"], !(raw is NSNull) else {
            if let cursor = JSONFlex.string(root["next_page"]), !cursor.isEmpty { throw ProviderError.parse }
            return nil
        }
        guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw ProviderError.parse }
        guard flag.boolValue else { return nil }
        guard let next = JSONFlex.string(root["next_page"]), !next.isEmpty else { throw ProviderError.parse }
        return next
    }

    static func snapshot(_ provider: Provider, window: QuotaWindow, extra: ExtraUsage? = nil, fetchedAt: Date) -> QuotaSnapshot {
        QuotaSnapshot(
            provider: provider,
            usedPercent: window.usedPercent,
            resetsAt: window.resetsAt,
            fetchedAt: fetchedAt,
            primaryTitle: window.title,
            windows: [window],
            extra: extra
        )
    }

    static func resetCache() {
        closedDayCache.removeAll()
        XAIBillingCache.reset()
    }

    fileprivate struct ClosedDayKey: Hashable, Sendable {
        var provider: Provider
        var keyHash: String
        var year: Int
        var month: Int
    }

    fileprivate struct ClosedDayEntry: Sendable {
        var closedBefore: Date
        var closedTotal: Double
        var closedDays: [Bucket]
        var reconciledAt: Date
    }

    private struct ClosedDayValue: Sendable {
        var closedBefore: Date
        var closedTotal: Double
        var closedDays: [Bucket]
    }

    private static let closedDayCache = GenerationCache<ClosedDayKey, ClosedDayValue>(
        limit: maxClosedDayEntries,
        ttl: reconciliationTTL
    )

    fileprivate static func closedDayKey(provider: Provider, keyHash: String, monthStart: Date, calendar: Calendar = .gregorianUTC) -> ClosedDayKey {
        let parts = calendar.dateComponents([.year, .month], from: monthStart)
        return ClosedDayKey(provider: provider, keyHash: keyHash, year: parts.year ?? 0, month: parts.month ?? 0)
    }

    fileprivate static func cachedClosedDays(
        provider: Provider,
        keyHash: String,
        monthStart: Date,
        tailStart: Date,
        generation: UInt64,
        now: Date
    ) -> ClosedDayEntry? {
        let key = closedDayKey(provider: provider, keyHash: keyHash, monthStart: monthStart)
        guard let found = closedDayCache.entry(for: key, generation: generation, now: now, where: {
            $0.closedBefore > monthStart && $0.closedBefore <= tailStart
        }) else { return nil }
        return ClosedDayEntry(
            closedBefore: found.value.closedBefore,
            closedTotal: found.value.closedTotal,
            closedDays: found.value.closedDays,
            reconciledAt: found.cachedAt
        )
    }

    fileprivate static func storeClosedDays(
        provider: Provider,
        keyHash: String,
        monthStart: Date,
        closedBefore: Date,
        closedTotal: Double,
        closedDays: [Bucket],
        reconciledAt: Date,
        generation: UInt64
    ) {
        let key = closedDayKey(provider: provider, keyHash: keyHash, monthStart: monthStart)
        closedDayCache.store(
            ClosedDayValue(closedBefore: closedBefore, closedTotal: closedTotal, closedDays: closedDays),
            for: key,
            generation: generation,
            at: reconciledAt,
            removing: { existing in
                existing.provider == key.provider && existing.keyHash == key.keyHash && existing != key
            }
        )
    }

    fileprivate static func invalidateClosedDays(provider: Provider, keyHash: String) {
        closedDayCache.removeAll { $0.provider == provider && $0.keyHash == keyHash }
    }
}

enum OpenAICostsParser {
    static func datedPage(from data: Data) throws -> OrgSpend.DatedPage {
        let root = try JSONFlex.object(from: data)
        let buckets = try OrgSpend.buckets(
            root,
            start: { JSONFlex.date($0["start_time"]) },
            amount: { JSONFlex.number(JSONFlex.dictionary($0["amount"])?["value"]) }
        )
        return OrgSpend.DatedPage(buckets: buckets, nextPage: try OrgSpend.nextPage(root))
    }
}

enum AnthropicCostParser {
    static func datedPage(from data: Data) throws -> OrgSpend.DatedPage {
        let root = try JSONFlex.object(from: data)
        let buckets = try OrgSpend.buckets(
            root,
            start: { JSONFlex.date($0["starting_at"]) },
            amount: { JSONFlex.number($0["amount"]) },
            scale: 100
        )
        return OrgSpend.DatedPage(buckets: buckets, nextPage: try OrgSpend.nextPage(root))
    }
}

enum XAIBillingParser {
    static func teamID(fromValidation data: Data) throws -> String {
        let root = try JSONFlex.object(from: data)
        if let scope = JSONFlex.string(root["scopeId"]), !scope.isEmpty {
            return scope
        }
        guard let team = JSONFlex.string(root["teamId"]), !team.isEmpty else { throw ProviderError.parse }
        return team
    }

    static func canWrite(fromValidation data: Data) -> Bool {
        guard let root = try? JSONFlex.object(from: data) else { return false }
        return (JSONFlex.array(root["acls"]) ?? []).compactMap { $0 as? String }.contains { acl in
            let lowered = acl.lowercased()
            return lowered.contains("write") || lowered.contains("create") || lowered.contains("delete") || lowered.contains("update") || lowered.hasSuffix(":*") || lowered == "*"
        }
    }

    static func invoice(from data: Data) throws -> (spend: Double, limit: Double?) {
        let root = try JSONFlex.object(from: data)
        guard let core = JSONFlex.dictionary(root["coreInvoice"]) else { throw ProviderError.parse }
        let hasAfterVat = core["amountAfterVat"].map { !($0 is NSNull) } ?? false
        guard let cents = hasAfterVat ? JSONFlex.cent(core["amountAfterVat"]) : JSONFlex.cent(core["amountBeforeVat"])
        else { throw ProviderError.parse }
        let limit = JSONFlex.cent(root["effectiveSpendingLimit"]).flatMap { $0 > 0 ? $0 / 100 : nil }
        return (cents / 100, limit)
    }

    static func prepaidCredits(from data: Data) throws -> Double {
        let root = try JSONFlex.object(from: data)
        guard let cents = JSONFlex.cent(root["total"]) else { throw ProviderError.parse }
        return max(-cents, 0) / 100
    }
}

enum XAIBillingCache {
    static let validationTTL: TimeInterval = 24 * 3600
    static let notFoundTTL: TimeInterval = 3600
    static let maxEntries = 16

    struct Validation: Sendable {
        var teamID: String
        var canWrite: Bool
    }

    private static let validations = GenerationCache<String, Validation>(limit: maxEntries, ttl: validationTTL)
    private static let prepaidNotFound = GenerationCache<String, Bool>(limit: maxEntries, ttl: notFoundTTL)

    static func reset() {
        validations.removeAll()
        prepaidNotFound.removeAll()
    }

    static func invalidate(keyHash: String) {
        validations.remove(for: keyHash)
        prepaidNotFound.remove(for: keyHash)
    }

    static func invalidateValidation(keyHash: String) {
        validations.remove(for: keyHash)
    }

    static func validation(for keyHash: String, generation: UInt64, now: Date) -> Validation? {
        validations.value(for: keyHash, generation: generation, now: now)
    }

    static func storeValidation(_ value: Validation, for keyHash: String, generation: UInt64, now: Date) {
        validations.store(value, for: keyHash, generation: generation, at: now)
    }

    static func isPrepaidNotFound(for keyHash: String, generation: UInt64, now: Date) -> Bool {
        prepaidNotFound.value(for: keyHash, generation: generation, now: now) == true
    }

    static func setPrepaidNotFound(_ at: Date?, for keyHash: String, generation: UInt64) {
        if let at {
            prepaidNotFound.store(true, for: keyHash, generation: generation, at: at)
        } else {
            prepaidNotFound.remove(for: keyHash)
        }
    }
}

extension APIKeyClient {
    static func orgSnapshot(for provider: Provider, key: String, now: Date = .now) async throws -> QuotaSnapshot {
        switch provider {
        case .openaiOrg:
            return try await fetchDailyOrgSpend(provider: provider, key: key, now: now) { start, page in
                var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
                components.queryItems = [
                    URLQueryItem(name: "start_time", value: String(Int(start.timeIntervalSince1970))),
                    URLQueryItem(name: "bucket_width", value: "1d"),
                    URLQueryItem(name: "limit", value: "31"),
                ] + (page.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
                let data = try await TokenroomHTTP.get(components.url!, token: key, provider: provider)
                let parsed = try OpenAICostsParser.datedPage(from: data)
                return (parsed.buckets, parsed.nextPage)
            }

        case .anthropicOrg:
            return try await fetchDailyOrgSpend(provider: provider, key: key, now: now) { start, page in
                let formattedStart = ISO8601DateFormatter().string(from: start)
                var components = URLComponents(string: "https://api.anthropic.com/v1/organizations/cost_report")!
                components.queryItems = [
                    URLQueryItem(name: "starting_at", value: formattedStart),
                    URLQueryItem(name: "bucket_width", value: "1d"),
                    URLQueryItem(name: "limit", value: "31"),
                ] + (page.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
                let data = try await TokenroomHTTP.get(
                    components.url!,
                    token: nil,
                    headers: ["x-api-key": key, "anthropic-version": "2023-06-01"],
                    provider: provider
                )
                let parsed = try AnthropicCostParser.datedPage(from: data)
                return (parsed.buckets, parsed.nextPage)
            }

        case .xaiOrg:
            return try await xaiOrgResult(key: key, now: now, forceFreshValidation: false).snapshot

        default:
            throw ProviderError.parse
        }
    }

    static func xaiOrgResult(key: String, now: Date = .now, forceFreshValidation: Bool = false) async throws -> (snapshot: QuotaSnapshot, canWrite: Bool) {
        let provider = Provider.xaiOrg
        let base = "https://management-api.x.ai"
        let keyHash = TokenroomHTTP.sha256Hex(key)
        let generation = TokenroomHTTP.sessionGeneration

        if forceFreshValidation {
            XAIBillingCache.invalidate(keyHash: keyHash)
        }

        let validation: XAIBillingCache.Validation
        let validationFromCache: Bool
        if !forceFreshValidation, let cached = XAIBillingCache.validation(for: keyHash, generation: generation, now: now) {
            validation = cached
            validationFromCache = true
        } else {
            let (data, response) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(URL(string: "\(base)/auth/management-keys/validation")!, token: key))
            if [401, 403, 404].contains(response.statusCode) {
                XAIBillingCache.invalidate(keyHash: keyHash)
            }
            try TokenroomHTTP.check(response, provider: provider)
            let team = try XAIBillingParser.teamID(fromValidation: data)
            let canWrite = XAIBillingParser.canWrite(fromValidation: data)
            validation = XAIBillingCache.Validation(teamID: team, canWrite: canWrite)
            if TokenroomHTTP.sessionGeneration == generation {
                XAIBillingCache.storeValidation(validation, for: keyHash, generation: generation, now: now)
            }
            validationFromCache = false
        }

        let teamPath = validation.teamID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? validation.teamID
        let prepaidURL = URL(string: "\(base)/v1/billing/teams/\(teamPath)/prepaid/balance")!
        let invoiceURL = URL(string: "\(base)/v1/billing/teams/\(teamPath)/postpaid/invoice/preview")!

        func fetchPrepaid() async -> Result<ExtraUsage?, any Error> {
            do {
                let (data, response) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(prepaidURL, token: key))
                if response.statusCode == 401 || response.statusCode == 403 {
                    XAIBillingCache.invalidate(keyHash: keyHash)
                }
                if response.statusCode == 404 {
                    if TokenroomHTTP.sessionGeneration == generation {
                        XAIBillingCache.setPrepaidNotFound(now, for: keyHash, generation: generation)
                    }
                    return .success(nil)
                }
                try TokenroomHTTP.check(response, provider: provider)
                if TokenroomHTTP.sessionGeneration == generation {
                    XAIBillingCache.setPrepaidNotFound(nil, for: keyHash, generation: generation)
                }
                let dollars = try XAIBillingParser.prepaidCredits(from: data)
                return .success(ExtraUsage(title: "Prepaid credits", amount: QuotaAmount(remaining: dollars, unit: "usd")))
            } catch {
                return .failure(error)
            }
        }

        func fetchInvoice() async -> Result<(data: Data, response: HTTPURLResponse), any Error> {
            do {
                let result = try await TokenroomHTTP.data(for: TokenroomHTTP.request(invoiceURL, token: key))
                if result.1.statusCode == 401 || result.1.statusCode == 403 {
                    XAIBillingCache.invalidate(keyHash: keyHash)
                }
                return .success(result)
            } catch {
                return .failure(error)
            }
        }

        let skippedPrepaid: Bool
        var credits: Result<ExtraUsage?, any Error>
        let invoiceOutcome: Result<(data: Data, response: HTTPURLResponse), any Error>
        if !forceFreshValidation && XAIBillingCache.isPrepaidNotFound(for: keyHash, generation: generation, now: now) {
            credits = .success(nil)
            skippedPrepaid = true
            invoiceOutcome = await fetchInvoice()
        } else {
            skippedPrepaid = false
            async let prepaidTask = fetchPrepaid()
            async let invoiceTask = fetchInvoice()
            (credits, invoiceOutcome) = await (prepaidTask, invoiceTask)
        }

        let data: Data
        let response: HTTPURLResponse
        switch invoiceOutcome {
        case .success(let fetched):
            (data, response) = fetched
        case .failure(let error):
            if case .failure(let creditError) = credits {
                switch creditError as? ProviderError {
                case .rateLimited?, .expired?: throw creditError
                default: break
                }
            }
            throw error
        }
        guard response.statusCode != 404 else {
            if skippedPrepaid {
                XAIBillingCache.setPrepaidNotFound(nil, for: keyHash, generation: generation)
                credits = await fetchPrepaid()
            }
            guard let found = try credits.get() else {
                if validationFromCache {
                    XAIBillingCache.invalidateValidation(keyHash: keyHash)
                }
                throw ProviderError.parse
            }
            let window = QuotaWindow(id: "balance", kind: .pool, title: "Prepaid credits", usedPercent: 0, resetsAt: nil, amount: found.amount, metered: false)
            return (OrgSpend.snapshot(provider, window: window, fetchedAt: now), validation.canWrite)
        }

        try TokenroomHTTP.check(response, provider: provider)
        let invoice = try XAIBillingParser.invoice(from: data)
        let extra: ExtraUsage?
        switch credits {
        case .success(let found):
            extra = found
        case .failure(let error):
            switch error as? ProviderError {
            case .rateLimited?, .expired?: throw error
            default: break
            }
            extra = nil
        }
        return (OrgSpend.snapshot(provider, window: OrgSpend.spendWindow(invoice.spend, limit: invoice.limit, now: now), extra: extra, fetchedAt: now), validation.canWrite)
    }

    private static func fetchDailyOrgSpend(
        provider: Provider,
        key: String,
        now: Date,
        fetchPage: (_ start: Date, _ page: String?) async throws -> (buckets: [OrgSpend.Bucket], nextPage: String?)
    ) async throws -> QuotaSnapshot {
        let month = OrgSpend.month(containing: now)
        let tailStart = OrgSpend.tailStart(for: now)
        let keyHash = TokenroomHTTP.sha256Hex(key)
        let generation = TokenroomHTTP.sessionGeneration

        let cached = OrgSpend.cachedClosedDays(
            provider: provider,
            keyHash: keyHash,
            monthStart: month.start,
            tailStart: tailStart,
            generation: generation,
            now: now
        )
        let queryStart = cached?.closedBefore ?? month.start

        var allBuckets: [OrgSpend.Bucket] = []
        var page: String?
        do {
            for _ in 0..<3 {
                let parsed = try await fetchPage(queryStart, page)
                allBuckets.append(contentsOf: parsed.buckets)
                page = parsed.nextPage
                if page == nil { break }
            }
        } catch let error as ProviderError {
            if case .expired = error {
                OrgSpend.invalidateClosedDays(provider: provider, keyHash: keyHash)
            }
            throw error
        }
        guard page == nil else { throw ProviderError.parse }

        let total: Double
        var counted: [OrgSpend.Bucket] = []
        if let cached {
            counted = cached.closedDays
            var tailTotal = 0.0
            var newlyClosed = 0.0
            var allDated = true
            for bucket in allBuckets {
                if let start = bucket.start {
                    guard start >= cached.closedBefore, start < month.end else { continue }
                    counted.append(bucket)
                    tailTotal += bucket.total
                    if tailStart > cached.closedBefore && start < tailStart {
                        newlyClosed += bucket.total
                    }
                } else {
                    allDated = false
                    counted.append(bucket)
                    tailTotal += bucket.total
                }
            }
            total = cached.closedTotal + tailTotal
            if tailStart > cached.closedBefore, allDated, TokenroomHTTP.sessionGeneration == generation {
                OrgSpend.storeClosedDays(
                    provider: provider,
                    keyHash: keyHash,
                    monthStart: month.start,
                    closedBefore: tailStart,
                    closedTotal: cached.closedTotal + newlyClosed,
                    closedDays: counted.filter { $0.start.map { $0 < tailStart } ?? false },
                    reconciledAt: cached.reconciledAt,
                    generation: generation
                )
            }
        } else {
            var sum = 0.0
            for bucket in allBuckets {
                if let start = bucket.start {
                    guard start >= month.start, start < month.end else { continue }
                }
                sum += bucket.total
                counted.append(bucket)
            }
            total = sum
            if tailStart > month.start, TokenroomHTTP.sessionGeneration == generation {
                var closedTotal = 0.0
                var canCache = true
                for bucket in allBuckets {
                    guard let start = bucket.start else {
                        canCache = false
                        break
                    }
                    guard start < month.end else { continue }
                    guard start >= month.start else {
                        canCache = false
                        break
                    }
                    if start < tailStart {
                        closedTotal += bucket.total
                    }
                }
                if canCache {
                    OrgSpend.storeClosedDays(
                        provider: provider,
                        keyHash: keyHash,
                        monthStart: month.start,
                        closedBefore: tailStart,
                        closedTotal: closedTotal,
                        closedDays: counted.filter { $0.start.map { $0 < tailStart } ?? false },
                        reconciledAt: now,
                        generation: generation
                    )
                }
            }
        }

        return OrgSpend.snapshot(provider, window: OrgSpend.spendWindow(total, days: OrgSpend.daily(counted, monthStart: month.start, now: now), now: now), fetchedAt: now)
    }
}
