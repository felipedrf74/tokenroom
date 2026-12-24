import Foundation
import Observation

@Observable @MainActor final class SkillsStore {
    enum Answer: Sendable {
        case body(Data, etag: String? = nil, lastModified: String? = nil)
        case notModified(etag: String? = nil, lastModified: String? = nil)
        case status(Int, retryAfter: String?)
        case unreachable, tooLarge, offline
    }
    static let budget: TimeInterval = 20
    static let serverErrorBackoff: [TimeInterval] = [5 * 60, 15 * 60]
    static let cacheFileName = "skills.json"
    private(set) var listings: [SkillListing] = []
    private(set) var sort: SkillSort = .trending
    private(set) var checkedAt: Date?
    private(set) var problem: String?
    var retryAt: Date? { retryDate(for: sort) }
    private(set) var isRefreshing = false
    private(set) var shelf: SkillShelf = .curated
    private(set) var curated = SkillSelection()
    private var ranked: [CuratedSkill] = []
    var connected: Set<Provider> = [] {
        didSet { if connected != oldValue { curate() } }
    }
    @ObservationIgnored var allowsRefresh: @MainActor @Sendable () -> Bool = { true }
    @ObservationIgnored private let fetch: @MainActor @Sendable (URLRequest) async -> Answer
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private let waitForAnswer: @Sendable (Task<Answer, Never>) async -> Answer
    @ObservationIgnored private let beforeDispatch: @Sendable () async -> Void
    @ObservationIgnored private let monotonicClock: @Sendable () -> TimeInterval
    @ObservationIgnored private let limitAnswer: @Sendable (TimeInterval, Task<Answer, Never>) async -> Answer?
    private final class Waiter: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isLive: Bool { lock.lock(); defer { lock.unlock() }; return !cancelled }
        func cancel() { lock.lock(); defer { lock.unlock() }; cancelled = true }
    }
    private final class Receipt: @unchecked Sendable {
        private let lock = NSLock()
        private var expired = false
        var isExpired: Bool { lock.lock(); defer { lock.unlock() }; return expired }
        func expire() { lock.lock(); defer { lock.unlock() }; expired = true }
    }
    private struct Request {
        var id: UUID
        var task: Task<Answer, Never>
        var answer: Task<Answer, Never>
        var receipt: Receipt
        var deadline: TimeInterval
        var issued = false
        var waiters: [UUID: Waiter]
    }
    private var running: [SkillSort: Request] = [:]
    private var results: [SkillSort: Saved] = [:]
    private var problems: [SkillSort: String] = [:]
    private var retries: [SkillSort: Date] = [:]
    private var backoffs: [SkillSort: (until: Date, failures: Int)] = [:]
    @ObservationIgnored private let directory: URL?

    struct Saved: Codable, Equatable {
        var items: [SkillListing]
        var checkedAt: Date
        var etag: String? = nil
        var lastModified: String? = nil
        var format: Int? = nil

        static let currentFormat = 2
        var isComplete: Bool { format == Self.currentFormat }
    }

    init(directory: URL? = nil,
         fetch: @escaping @MainActor @Sendable (URLRequest) async -> Answer = SkillsStore.get,
         clock: @escaping @Sendable () -> Date = { .now },
         waitForAnswer: @escaping @Sendable (Task<Answer, Never>) async -> Answer = { task in
             await TimeLimit.run(SkillsStore.budget, otherwise: Answer.unreachable) { await task.value }
         },
         beforeDispatch: @escaping @Sendable () async -> Void = {},
         monotonicClock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         limitAnswer: @escaping @Sendable (TimeInterval, Task<Answer, Never>) async -> Answer? = { seconds, task in
             await TimeLimit.run(seconds, otherwise: Optional<Answer>.none) { await task.value }
         }) {
        self.fetch = fetch; self.clock = clock; self.waitForAnswer = waitForAnswer
        self.beforeDispatch = beforeDispatch; self.monotonicClock = monotonicClock; self.limitAnswer = limitAnswer
        self.directory = directory
        for (sort, saved) in Self.load(from: directory) { results[sort] = saved }
        curate()
        presentSelection()
    }

    static func load(from directory: URL?) -> [SkillSort: Saved] {
        guard let url = directory?.appendingPathComponent(cacheFileName), let data = try? Data(contentsOf: url),
              let saved = try? RelayEnvelope.decoder.decode([String: Saved].self, from: data) else { return [:] }
        var lists = Dictionary(saved.compactMap { key, value in SkillSort(rawValue: key).map { ($0, value) } }) { first, _ in first }
        if var trending = lists[.trending] {
            for index in trending.items.indices { trending.items[index].updatedAt = nil }
            lists[.trending] = trending
        }
        for (sort, list) in lists where !list.isComplete {
            lists[sort]?.etag = nil
            lists[sort]?.lastModified = nil
        }
        return lists
    }

    private func save() {
        guard let url = directory?.appendingPathComponent(Self.cacheFileName) else { return }
        let saved = Dictionary(uniqueKeysWithValues: results.map { ($0.key.rawValue, $0.value) })
        guard let data = try? RelayEnvelope.encoder.encode(saved) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func validator(for sort: SkillSort) -> SkillFeed.Validator? {
        guard let saved = results[sort], saved.etag != nil || saved.lastModified != nil else { return nil }
        return SkillFeed.Validator(etag: saved.etag, lastModified: saved.lastModified)
    }

    func show(_ shelf: SkillShelf, force: Bool = false) async {
        switch shelf {
        case .curated: await refreshCurated(force: force)
        case .ranking(let sort): await refresh(sort: sort, force: force)
        }
    }

    func refreshCurated(force: Bool = false) async {
        guard !Task.isCancelled, allowsRefresh() else { return }
        shelf = .curated
        await withTaskGroup(of: Void.self) { group in
            for source in SkillSelection.sources { group.addTask { await self.load(source, force: force) } }
        }
    }

    func refresh(sort selected: SkillSort, force: Bool = false) async {
        guard !Task.isCancelled, allowsRefresh() else { return }
        shelf = .ranking(selected)
        sort = selected
        await load(selected, force: force)
    }

    var shelfCheckedAt: Date? {
        shelf == .curated ? SkillSelection.sources.compactMap { results[$0]?.checkedAt }.min() : checkedAt
    }

    var shelfRetryAt: Date? {
        shelf == .curated ? SkillSelection.sources.compactMap(retryDate).max() : retryAt
    }

    private func retryDate(for sort: SkillSort) -> Date? {
        retries[sort].flatMap { $0 >= clock() ? $0 : nil }
    }

    var isShelfRefreshing: Bool {
        shelf == .curated ? SkillSelection.sources.contains(where: isLoading) : isRefreshing
    }

    var failedSources: [SkillSort] { SkillSelection.sources.filter { problems[$0] != nil } }

    private static let offline = "Skills will load when you're online."

    var shelfProblem: String? {
        guard shelf == .curated else { return problem }
        let failed = failedSources
        guard let first = failed.first else { return nil }
        if curated.skills.isEmpty || failed.count == SkillSelection.sources.count { return problems[first] }
        if failed.allSatisfy({ problems[$0] == Self.offline }) { return "More skills will load when you're online." }
        let names = failed.map { "\($0.label) list" }.joined(separator: " and ")
        return failed.allSatisfy { results[$0] == nil }
            ? "Couldn't load ClawHub's \(names). These picks come from the rest."
            : "Couldn't check ClawHub's \(names). These picks use its last available result."
    }

    private func curate() {
        curated = SkillSelection.curate(results.mapValues(\.items), connected: connected, now: clock())
    }

    var rows: [CuratedSkill] { shelf == .curated ? curated.shown() : ranked }

    private func isLoading(_ sort: SkillSort) -> Bool {
        running[sort].map { !$0.receipt.isExpired && $0.waiters.values.contains(where: { $0.isLive }) } == true
    }

    private func load(_ selected: SkillSort, force: Bool) async {
        presentSelection()
        guard !Task.isCancelled else { return }
        let now = clock()
        if let retry = retries[selected], retry > now { return }
        if !force, let backoff = backoffs[selected], backoff.until > now { return }
        if running[selected] == nil, !force, let result = results[selected], result.isComplete, now.timeIntervalSince(result.checkedAt) < 15 * 60 { return }
        let waiter = UUID(), interest = Waiter()
        let task: Task<Answer, Never>
        let requestID: UUID
        if var existing = running[selected] {
            existing.waiters[waiter] = interest
            running[selected] = existing
            task = existing.answer; requestID = existing.id
        }
        else {
            let fetch = fetch, beforeDispatch = beforeDispatch, monotonic = monotonicClock, limit = limitAnswer
            let id = UUID(), receipt = Receipt(), deadline = monotonic() + Self.budget
            let physical = Task { @MainActor [weak self] in
                await beforeDispatch()
                guard !Task.isCancelled, self?.prepareDispatch(sort: selected, requestID: id) == true else {
                    self?.discardUnissued(sort: selected, requestID: id)
                    return Answer.unreachable
                }
                let validator = self?.validator(for: selected)
                let answer = await fetch(SkillFeed.request(sort: selected, validator: validator))
                self?.completed(answer, sort: selected, requestID: id)
                return answer
            }
            task = Task.detached { [weak self] in
                if let answer = await limit(max(0, deadline - monotonic()), physical) { return answer }
                receipt.expire()
                physical.cancel()
                await self?.expired(sort: selected, requestID: id)
                return Answer.unreachable
            }
            running[selected] = Request(id: id, task: physical, answer: task, receipt: receipt,
                                        deadline: deadline, waiters: [waiter: interest]); requestID = id
        }
        presentSelection()
        let wait = waitForAnswer
        let answer = await withTaskCancellationHandler {
            await wait(task)
        } onCancel: {
            interest.cancel()
            Task { @MainActor [weak self] in self?.releaseWaiter(waiter, sort: selected, requestID: requestID) }
        }
        if !Task.isCancelled, case .unreachable = answer, let request = running[selected], request.id == requestID, request.issued {
            problems[selected] = "Couldn't reach ClawHub. Check your connection and retry."
        }
        releaseWaiter(waiter, sort: selected, requestID: requestID)
        presentSelection()
    }
    private func prepareDispatch(sort selected: SkillSort, requestID: UUID) -> Bool {
        guard var request = running[selected], request.id == requestID,
              !request.receipt.isExpired, monotonicClock() < request.deadline,
              request.waiters.values.contains(where: { $0.isLive }), allowsRefresh() else { return false }
        request.issued = true
        running[selected] = request
        return true
    }
    private func discardUnissued(sort selected: SkillSort, requestID: UUID) {
        guard let request = running[selected], request.id == requestID, !request.issued else { return }
        running[selected] = nil
        presentSelection()
    }
    private func expired(sort selected: SkillSort, requestID: UUID) {
        guard let request = running[selected], request.id == requestID else { return }
        if request.issued, request.waiters.values.contains(where: { $0.isLive }) {
            problems[selected] = "Couldn't reach ClawHub. Check your connection and retry."
        }
        presentSelection()
    }
    private func releaseWaiter(_ waiter: UUID, sort selected: SkillSort, requestID: UUID) {
        guard var request = running[selected], request.id == requestID, request.waiters.removeValue(forKey: waiter) != nil else { return }
        if !request.waiters.values.contains(where: { $0.isLive }) { request.task.cancel() }
        running[selected] = request
        presentSelection()
    }
    private func completed(_ answer: Answer, sort selected: SkillSort, requestID: UUID) {
        guard let request = running[selected], request.id == requestID else { return }
        let hasLiveWaiter = request.waiters.values.contains(where: { $0.isLive })
        if case let .status(code, retry) = answer, code == 429 {
            retries[selected] = Self.retryDate(retry, now: clock())
            problems[selected] = "ClawHub asked us to wait before trying again."
        } else if !request.task.isCancelled, !request.receipt.isExpired, monotonicClock() < request.deadline, hasLiveWaiter {
            let hasRetainedRows = results[selected]?.items.isEmpty == false
            retries[selected] = nil
            switch answer {
            case .body(let data, let etag, let lastModified):
                if let page = try? SkillFeed.parse(data, limit: selected.limit) {
                    results[selected] = Saved(items: page.listings, checkedAt: clock(), etag: etag, lastModified: lastModified, format: Saved.currentFormat)
                    problems[selected] = nil; backoffs[selected] = nil
                    save()
                    if SkillSelection.sources.contains(selected) { curate() }
                } else {
                    problems[selected] = hasRetainedRows
                        ? "ClawHub returned an unreadable ranking. Showing the last available result."
                        : "ClawHub returned an unreadable ranking. Try again later."
                }
            case .notModified(let etag, let lastModified):
                if var existing = results[selected] {
                    existing.checkedAt = clock()
                    if let etag { existing.etag = etag }
                    if let lastModified { existing.lastModified = lastModified }
                    results[selected] = existing
                    problems[selected] = nil; backoffs[selected] = nil
                    save()
                } else {
                    problems[selected] = "ClawHub is unavailable. Try again later."
                }
            case .status(let code, _):
                problems[selected] = "ClawHub is unavailable. Try again later."
                if (500..<600).contains(code) {
                    let failures = (backoffs[selected]?.failures ?? 0) + 1
                    let wait = Self.serverErrorBackoff[min(failures, Self.serverErrorBackoff.count) - 1]
                    backoffs[selected] = (clock().addingTimeInterval(wait), failures)
                }
            case .unreachable: problems[selected] = "Couldn't reach ClawHub. Check your connection and retry."
            case .tooLarge: problems[selected] = "Couldn't read ClawHub's ranking: it was larger than Tokenroom reads (2 MB)."
            case .offline:
                problems[selected] = hasRetainedRows ? nil : Self.offline
            }
        } else if hasLiveWaiter {
            problems[selected] = "Couldn't reach ClawHub. Check your connection and retry."
        }
        running[selected] = nil
        presentSelection()
    }
    private func presentSelection() {
        let items = results[sort]?.items ?? []
        if listings != items {
            listings = items
            ranked = items.map { CuratedSkill(listing: $0, category: .of($0), reasons: []) }
        }
        checkedAt = results[sort]?.checkedAt
        problem = problems[sort]
        isRefreshing = isLoading(sort)
    }
    private static func retryDate(_ header: String?, now: Date) -> Date {
        guard let date = TokenroomHTTP.retryDate(header, now: now),
              date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 <= 253_402_300_799 else {
            return now.addingTimeInterval(15 * 60)
        }
        return max(now, date)
    }
    static func get(_ request: URLRequest) async -> Answer {
        guard !Task.isCancelled else { return .unreachable }
        return await download(request)
    }

    @concurrent nonisolated static func download(_ request: URLRequest, session: URLSession = NewsFetcher.session, sizeLimit: Int = SkillFeed.sizeLimit) async -> Answer {
        guard TokenroomRedirectPolicy.isSecureEndpoint(request.url) else { return .unreachable }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { return .unreachable }
            if http.statusCode == 304 {
                return .notModified(
                    etag: http.value(forHTTPHeaderField: "ETag"),
                    lastModified: http.value(forHTTPHeaderField: "Last-Modified")
                )
            }
            guard (200..<300).contains(http.statusCode) else { return .status(http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After")) }
            var data = Data()
            var buffer: [UInt8] = []
            buffer.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                guard data.count + buffer.count < sizeLimit else { return .tooLarge }
                buffer.append(byte)
                if buffer.count == buffer.capacity {
                    data.append(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            data.append(contentsOf: buffer)
            return .body(
                data,
                etag: http.value(forHTTPHeaderField: "ETag"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified")
            )
        } catch let error as URLError where !Task.isCancelled && TokenroomHTTP.meansOffline(error) {
            return .offline
        } catch { return .unreachable }
    }
}
