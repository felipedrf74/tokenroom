import Foundation
import Synchronization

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

    static func spendWindow(_ spend: Double, limit: Double? = nil, now: Date, calendar: Calendar = .gregorianUTC) -> QuotaWindow {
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
            metered: metered
        )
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

    static func sum(_ root: [String: Any], amount: ([String: Any]) -> Double?) throws -> Double {
        try buckets(root, start: { _ in nil }, amount: amount).reduce(0) { $0 + $1.total }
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
        closedDayCache.withLock { $0.removeAll() }
        XAIBillingCache.reset()
    }

    fileprivate struct ClosedDayKey: Hashable, Sendable {
        var provider: Provider
        var keyHash: String
        var year: Int
        var month: Int
    }

    fileprivate struct ClosedDayEntry: Sendable {
        var generation: UInt64
        var closedBefore: Date
        var closedTotal: Double
        var reconciledAt: Date
        var lastUsedSequence: UInt64
    }

    private struct ClosedDayStore: Sendable {
        var entries: [ClosedDayKey: ClosedDayEntry] = [:]
        var sequence: UInt64 = 0

        mutating func removeAll() {
            entries.removeAll()
        }

        mutating func validEntry(
            for key: ClosedDayKey,
            generation: UInt64,
            monthStart: Date,
            tailStart: Date,
            now: Date
        ) -> ClosedDayEntry? {
            guard var entry = entries[key] else { return nil }
            let age = now.timeIntervalSince(entry.reconciledAt)
            guard entry.generation == generation,
                  age >= 0, age < OrgSpend.reconciliationTTL,
                  entry.closedBefore > monthStart,
                  entry.closedBefore <= tailStart
            else {
                entries.removeValue(forKey: key)
                return nil
            }
            sequence &+= 1
            entry.lastUsedSequence = sequence
            entries[key] = entry
            return entry
        }

        mutating func store(_ entry: ClosedDayEntry, for key: ClosedDayKey) {
            entries = entries.filter { existingKey, _ in
                !(existingKey.provider == key.provider && existingKey.keyHash == key.keyHash && existingKey != key)
            }
            var stored = entry
            sequence &+= 1
            stored.lastUsedSequence = sequence
            entries[key] = stored
            if entries.count > OrgSpend.maxClosedDayEntries,
               let oldest = entries.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                entries.removeValue(forKey: oldest)
            }
        }

        mutating func remove(provider: Provider, keyHash: String) {
            entries = entries.filter { !($0.key.provider == provider && $0.key.keyHash == keyHash) }
        }
    }

    private static let closedDayCache = Mutex(ClosedDayStore())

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
        return closedDayCache.withLock {
            $0.validEntry(for: key, generation: generation, monthStart: monthStart, tailStart: tailStart, now: now)
        }
    }

    fileprivate static func storeClosedDays(
        provider: Provider,
        keyHash: String,
        monthStart: Date,
        closedBefore: Date,
        closedTotal: Double,
        reconciledAt: Date,
        generation: UInt64
    ) {
        let key = closedDayKey(provider: provider, keyHash: keyHash, monthStart: monthStart)
        let entry = ClosedDayEntry(
            generation: generation,
            closedBefore: closedBefore,
            closedTotal: closedTotal,
            reconciledAt: reconciledAt,
            lastUsedSequence: 0
        )
        closedDayCache.withLock { $0.store(entry, for: key) }
    }

    fileprivate static func invalidateClosedDays(provider: Provider, keyHash: String) {
        closedDayCache.withLock { $0.remove(provider: provider, keyHash: keyHash) }
    }
}

enum OpenAICostsParser {
    struct Page {
        var total: Double
        var nextPage: String?
    }

    struct DatedPage {
        var buckets: [OrgSpend.Bucket]
        var nextPage: String?
    }

    static func page(from data: Data) throws -> Page {
        let dated = try datedPage(from: data)
        return Page(total: dated.buckets.reduce(0) { $0 + $1.total }, nextPage: dated.nextPage)
    }

    static func datedPage(from data: Data) throws -> DatedPage {
        let root = try JSONFlex.object(from: data)
        let buckets = try OrgSpend.buckets(
            root,
            start: { JSONFlex.date($0["start_time"]) },
            amount: { JSONFlex.number(JSONFlex.dictionary($0["amount"])?["value"]) }
        )
        return DatedPage(buckets: buckets, nextPage: try OrgSpend.nextPage(root))
    }
}

enum AnthropicCostParser {
    struct Page {
        var total: Double
        var nextPage: String?
    }

    struct DatedPage {
        var buckets: [OrgSpend.Bucket]
        var nextPage: String?
    }

    static func page(from data: Data) throws -> Page {
        let dated = try datedPage(from: data)
        return Page(total: dated.buckets.reduce(0) { $0 + $1.total }, nextPage: dated.nextPage)
    }

    static func datedPage(from data: Data) throws -> DatedPage {
        let root = try JSONFlex.object(from: data)
        let buckets = try OrgSpend.buckets(
            root,
            start: { JSONFlex.date($0["starting_at"]) },
            amount: { JSONFlex.number($0["amount"]) },
            scale: 100
        )
        return DatedPage(buckets: buckets, nextPage: try OrgSpend.nextPage(root))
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

    private struct ValidationEntry: Sendable {
        var generation: UInt64
        var value: Validation
        var cachedAt: Date
        var lastUsedSequence: UInt64
    }

    private struct NotFoundEntry: Sendable {
        var generation: UInt64
        var prepaidNotFoundAt: Date?
        var invoiceNotFoundAt: Date?
        var lastUsedSequence: UInt64
    }

    private struct Store: Sendable {
        var validations: [String: ValidationEntry] = [:]
        var notFound: [String: NotFoundEntry] = [:]
        var sequence: UInt64 = 0

        mutating func reset() {
            validations.removeAll()
            notFound.removeAll()
        }

        mutating func invalidate(keyHash: String) {
            validations.removeValue(forKey: keyHash)
            notFound.removeValue(forKey: keyHash)
        }

        mutating func invalidateValidation(keyHash: String) {
            validations.removeValue(forKey: keyHash)
        }

        mutating func validation(for keyHash: String, generation: UInt64, now: Date) -> Validation? {
            guard var entry = validations[keyHash] else { return nil }
            let age = now.timeIntervalSince(entry.cachedAt)
            guard entry.generation == generation, age >= 0, age < XAIBillingCache.validationTTL else {
                validations.removeValue(forKey: keyHash)
                return nil
            }
            sequence &+= 1
            entry.lastUsedSequence = sequence
            validations[keyHash] = entry
            return entry.value
        }

        mutating func storeValidation(_ value: Validation, for keyHash: String, generation: UInt64, now: Date) {
            sequence &+= 1
            validations[keyHash] = ValidationEntry(
                generation: generation,
                value: value,
                cachedAt: now,
                lastUsedSequence: sequence
            )
            if validations.count > XAIBillingCache.maxEntries,
               let oldest = validations.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                validations.removeValue(forKey: oldest)
            }
        }

        mutating func isPrepaidNotFound(for keyHash: String, generation: UInt64, now: Date) -> Bool {
            guard var entry = notFound[keyHash], entry.generation == generation, let at = entry.prepaidNotFoundAt else {
                return false
            }
            let age = now.timeIntervalSince(at)
            guard age >= 0, age < XAIBillingCache.notFoundTTL else {
                entry.prepaidNotFoundAt = nil
                if entry.invoiceNotFoundAt == nil {
                    notFound.removeValue(forKey: keyHash)
                } else {
                    notFound[keyHash] = entry
                }
                return false
            }
            sequence &+= 1
            entry.lastUsedSequence = sequence
            notFound[keyHash] = entry
            return true
        }

        mutating func isInvoiceNotFound(for keyHash: String, generation: UInt64, now: Date) -> Bool {
            guard var entry = notFound[keyHash], entry.generation == generation, let at = entry.invoiceNotFoundAt else {
                return false
            }
            let age = now.timeIntervalSince(at)
            guard age >= 0, age < XAIBillingCache.notFoundTTL else {
                entry.invoiceNotFoundAt = nil
                if entry.prepaidNotFoundAt == nil {
                    notFound.removeValue(forKey: keyHash)
                } else {
                    notFound[keyHash] = entry
                }
                return false
            }
            sequence &+= 1
            entry.lastUsedSequence = sequence
            notFound[keyHash] = entry
            return true
        }

        mutating func setPrepaidNotFound(_ at: Date?, for keyHash: String, generation: UInt64) {
            var entry = notFound[keyHash]?.generation == generation
                ? notFound[keyHash]!
                : NotFoundEntry(generation: generation, prepaidNotFoundAt: nil, invoiceNotFoundAt: nil, lastUsedSequence: 0)
            entry.prepaidNotFoundAt = at
            saveNotFound(entry, for: keyHash)
        }

        mutating func setInvoiceNotFound(_ at: Date?, for keyHash: String, generation: UInt64) {
            var entry = notFound[keyHash]?.generation == generation
                ? notFound[keyHash]!
                : NotFoundEntry(generation: generation, prepaidNotFoundAt: nil, invoiceNotFoundAt: nil, lastUsedSequence: 0)
            entry.invoiceNotFoundAt = at
            saveNotFound(entry, for: keyHash)
        }

        private mutating func saveNotFound(_ entry: NotFoundEntry, for keyHash: String) {
            if entry.prepaidNotFoundAt == nil && entry.invoiceNotFoundAt == nil {
                notFound.removeValue(forKey: keyHash)
                return
            }
            var stored = entry
            sequence &+= 1
            stored.lastUsedSequence = sequence
            notFound[keyHash] = stored
            if notFound.count > XAIBillingCache.maxEntries,
               let oldest = notFound.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                notFound.removeValue(forKey: oldest)
            }
        }
    }

    private static let store = Mutex(Store())

    static func reset() {
        store.withLock { $0.reset() }
    }

    static func invalidate(keyHash: String) {
        store.withLock { $0.invalidate(keyHash: keyHash) }
    }

    static func invalidateValidation(keyHash: String) {
        store.withLock { $0.invalidateValidation(keyHash: keyHash) }
    }

    static func validation(for keyHash: String, generation: UInt64, now: Date) -> Validation? {
        store.withLock { $0.validation(for: keyHash, generation: generation, now: now) }
    }

    static func storeValidation(_ value: Validation, for keyHash: String, generation: UInt64, now: Date) {
        store.withLock { $0.storeValidation(value, for: keyHash, generation: generation, now: now) }
    }

    static func isPrepaidNotFound(for keyHash: String, generation: UInt64, now: Date) -> Bool {
        store.withLock { $0.isPrepaidNotFound(for: keyHash, generation: generation, now: now) }
    }

    static func isInvoiceNotFound(for keyHash: String, generation: UInt64, now: Date) -> Bool {
        store.withLock { $0.isInvoiceNotFound(for: keyHash, generation: generation, now: now) }
    }

    static func setPrepaidNotFound(_ at: Date?, for keyHash: String, generation: UInt64) {
        store.withLock { $0.setPrepaidNotFound(at, for: keyHash, generation: generation) }
    }

    static func setInvoiceNotFound(_ at: Date?, for keyHash: String, generation: UInt64) {
        store.withLock { $0.setInvoiceNotFound(at, for: keyHash, generation: generation) }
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

        let skippedPrepaid: Bool
        var credits: Result<ExtraUsage?, any Error>
        if !forceFreshValidation && XAIBillingCache.isPrepaidNotFound(for: keyHash, generation: generation, now: now) {
            credits = .success(nil)
            skippedPrepaid = true
        } else {
            credits = await fetchPrepaid()
            skippedPrepaid = false
        }

        if !forceFreshValidation && XAIBillingCache.isInvoiceNotFound(for: keyHash, generation: generation, now: now) {
            switch credits {
            case .success(let found?):
                let window = QuotaWindow(id: "balance", kind: .pool, title: "Prepaid credits", usedPercent: 0, resetsAt: nil, amount: found.amount, metered: false)
                return (OrgSpend.snapshot(provider, window: window, fetchedAt: now), validation.canWrite)
            case .failure(let error):
                throw error
            case .success(nil):
                XAIBillingCache.setInvoiceNotFound(nil, for: keyHash, generation: generation)
            }
        }

        let (data, response) = try await TokenroomHTTP.data(for: TokenroomHTTP.request(invoiceURL, token: key))
        if response.statusCode == 401 || response.statusCode == 403 {
            XAIBillingCache.invalidate(keyHash: keyHash)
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
            if TokenroomHTTP.sessionGeneration == generation {
                XAIBillingCache.setInvoiceNotFound(now, for: keyHash, generation: generation)
            }
            let window = QuotaWindow(id: "balance", kind: .pool, title: "Prepaid credits", usedPercent: 0, resetsAt: nil, amount: found.amount, metered: false)
            return (OrgSpend.snapshot(provider, window: window, fetchedAt: now), validation.canWrite)
        }

        if TokenroomHTTP.sessionGeneration == generation {
            XAIBillingCache.setInvoiceNotFound(nil, for: keyHash, generation: generation)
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
        if let cached {
            var tailTotal = 0.0
            var newlyClosed = 0.0
            var allDated = true
            for bucket in allBuckets {
                if let start = bucket.start {
                    guard start >= cached.closedBefore else { continue }
                    tailTotal += bucket.total
                    if tailStart > cached.closedBefore && start < tailStart {
                        newlyClosed += bucket.total
                    }
                } else {
                    allDated = false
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
                    reconciledAt: cached.reconciledAt,
                    generation: generation
                )
            }
        } else {
            total = allBuckets.reduce(0) { $0 + $1.total }
            if tailStart > month.start, TokenroomHTTP.sessionGeneration == generation {
                var closedTotal = 0.0
                var canCache = true
                for bucket in allBuckets {
                    guard let start = bucket.start, start >= month.start else {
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
                        reconciledAt: now,
                        generation: generation
                    )
                }
            }
        }

        return OrgSpend.snapshot(provider, window: OrgSpend.spendWindow(total, now: now), fetchedAt: now)
    }
}
