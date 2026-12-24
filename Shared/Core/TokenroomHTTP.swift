import CryptoKit
import Foundation
import Synchronization

enum TokenroomHTTP {
    static let timeout: TimeInterval = 12
    static let fetchBudget: TimeInterval = 20
    static let defaultRetryAfter: TimeInterval = 15 * 60
    static let maxConditionalEntries = 64
    static let maxConditionalEntryBytes = 256 * 1024

    private struct TransportState: Sendable {
        var sessionOverride: URLSession?
        var generation: UInt64 = 0
        var conditional = ConditionalStore()
    }

    private static let transportState = Mutex(TransportState())

    static var session: URLSession {
        transportState.withLock { $0.sessionOverride } ?? defaultSession
    }

    static var sessionGeneration: UInt64 {
        transportState.withLock { $0.generation }
    }

    static func overrideSession(_ session: URLSession?) {
        transportState.withLock { state in
            state.sessionOverride = session
            state.generation &+= 1
            state.conditional.removeAll()
        }
    }

    static func resetConditionalCache() {
        transportState.withLock { $0.conditional.removeAll() }
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private struct ConditionalKey: Hashable, Sendable {
        var url: String
        var headerDigest: String
    }

    private struct ConditionalEntry: Sendable {
        var revision: UInt64
        var etag: String?
        var lastModified: String?
        var body: Data
        var headerFields: [String: String]
        var lastUsedSequence: UInt64
    }

    private struct ConditionalStore: Sendable {
        var entries: [ConditionalKey: ConditionalEntry] = [:]
        var sequence: UInt64 = 0
        var nextRevision: UInt64 = 0

        mutating func removeAll() {
            entries.removeAll()
        }

        mutating func entry(for key: ConditionalKey) -> ConditionalEntry? {
            guard var entry = entries[key] else { return nil }
            sequence &+= 1
            entry.lastUsedSequence = sequence
            entries[key] = entry
            return entry
        }

        mutating func store(_ entry: ConditionalEntry, for key: ConditionalKey) {
            var stored = entry
            nextRevision &+= 1
            stored.revision = nextRevision
            sequence &+= 1
            stored.lastUsedSequence = sequence
            entries[key] = stored
            if entries.count > TokenroomHTTP.maxConditionalEntries,
               let oldest = entries.min(by: { $0.value.lastUsedSequence < $1.value.lastUsedSequence })?.key {
                entries.removeValue(forKey: oldest)
            }
        }

        mutating func updateIfUnchanged(_ updated: ConditionalEntry, expectedRevision: UInt64, for key: ConditionalKey) {
            guard entries[key]?.revision == expectedRevision else { return }
            var stored = updated
            stored.revision = expectedRevision
            sequence &+= 1
            stored.lastUsedSequence = sequence
            entries[key] = stored
        }

        mutating func remove(for key: ConditionalKey) {
            entries.removeValue(forKey: key)
        }
    }

    private static let conditionalOptOutHosts: Set<String> = ["api.kimi.com", "api.kimi.ai"]

    private static func allowsConditionalCaching(for request: URLRequest) -> Bool {
        guard (request.httpMethod ?? "GET").uppercased() == "GET",
              let url = request.url,
              let host = url.host?.lowercased(),
              !conditionalOptOutHosts.contains(host)
        else { return false }
        let fields = request.allHTTPHeaderFields ?? [:]
        let hasExplicitValidator = fields.keys.contains { key in
            let lowered = key.lowercased()
            return lowered == "if-none-match" || lowered == "if-modified-since"
        }
        return !hasExplicitValidator
    }

    private static func conditionalKey(for request: URLRequest) -> ConditionalKey? {
        guard let url = request.url?.absoluteString else { return nil }
        var fields: [(String, String)] = []
        if let headers = request.allHTTPHeaderFields {
            fields.reserveCapacity(headers.count)
            for (rawKey, value) in headers {
                let key = rawKey.lowercased()
                if key == "if-none-match" || key == "if-modified-since" { continue }
                fields.append((key, value))
            }
        }
        fields.sort { lhs, rhs in
            lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
        }
        var hasher = SHA256()
        for (key, value) in fields {
            hasher.update(data: Data(key.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(value.utf8))
            hasher.update(data: Data([1]))
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return ConditionalKey(url: url, headerDigest: digest)
    }

    private static func sanitizedHeaders(from response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            guard let key = rawKey as? String else { continue }
            let lowered = key.lowercased()
            if lowered == "set-cookie" || lowered == "set-cookie2" { continue }
            headers[key] = String(describing: rawValue)
        }
        return headers
    }

    private static func mergedHeaders(base: [String: String], overlay: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        var canonicalKeyByLower: [String: String] = [:]
        for (key, value) in base {
            let lowered = key.lowercased()
            if lowered == "set-cookie" || lowered == "set-cookie2" { continue }
            canonicalKeyByLower[lowered] = key
            result[key] = value
        }
        for (key, value) in overlay {
            let lowered = key.lowercased()
            if lowered == "set-cookie" || lowered == "set-cookie2" { continue }
            if let existing = canonicalKeyByLower[lowered], existing != key {
                result.removeValue(forKey: existing)
            }
            canonicalKeyByLower[lowered] = key
            result[key] = value
        }
        return result
    }

    private static func forbidsCaching(_ response: HTTPURLResponse) -> Bool {
        guard let cacheControl = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() else {
            return false
        }
        return cacheControl.split(separator: ",").contains {
            $0.trimmingCharacters(in: .whitespaces) == "no-store"
        }
    }

    private static func trimmedHeader(_ response: HTTPURLResponse, name: String) -> String? {
        guard let value = response.value(forHTTPHeaderField: name)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else { return nil }
        return value
    }

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 5
        configuration.httpAdditionalHeaders = ["User-Agent": TokenroomIdentity.userAgent]
        return URLSession(configuration: configuration, delegate: redirectDelegate, delegateQueue: nil)
    }()

    private static let redirectDelegate = TokenroomRedirectDelegate()

    final class Reach: Sendable {
        private let tally = Mutex((answers: 0, offline: 0))

        var neverLeftTheDevice: Bool { tally.withLock { $0.answers == 0 && $0.offline > 0 } }

        func noteAnswer() { tally.withLock { $0.answers += 1 } }
        func noteOffline() { tally.withLock { $0.offline += 1 } }
    }

    @TaskLocal static var reach: Reach?

    static func meansOffline(_ error: URLError) -> Bool {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            true
        default:
            false
        }
    }

    static func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        guard TokenroomRedirectPolicy.isSecureEndpoint(request.url) else { throw ProviderError.unreachable }
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let cacheKey = allowsConditionalCaching(for: request) ? conditionalKey(for: request) : nil
        let (activeSession, generation, cachedEntry): (URLSession, UInt64, ConditionalEntry?) = transportState.withLock { state in
            let session = state.sessionOverride ?? defaultSession
            let entry = cacheKey.flatMap { state.conditional.entry(for: $0) }
            return (session, state.generation, entry)
        }
        if let entry = cachedEntry {
            if let etag = entry.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = entry.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        do {
            let (data, response) = try await activeSession.data(for: request, delegate: redirectDelegate)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.unreachable
            }
            reach?.noteAnswer()

            if let cacheKey {
                if http.statusCode == 304, var entry = cachedEntry {
                    let expectedRevision = entry.revision
                    let responseHeaders = sanitizedHeaders(from: http)
                    let merged = mergedHeaders(base: entry.headerFields, overlay: responseHeaders)
                    if let etag = trimmedHeader(http, name: "ETag") {
                        entry.etag = etag
                    }
                    if let lastModified = trimmedHeader(http, name: "Last-Modified") {
                        entry.lastModified = lastModified
                    }
                    entry.headerFields = merged
                    let forbids = forbidsCaching(http)
                    transportState.withLock { state in
                        guard state.generation == generation else { return }
                        if forbids {
                            state.conditional.remove(for: cacheKey)
                        } else {
                            state.conditional.updateIfUnchanged(entry, expectedRevision: expectedRevision, for: cacheKey)
                        }
                    }
                    let responseURL = http.url ?? request.url!
                    let synthesized = HTTPURLResponse(
                        url: responseURL,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: merged
                    ) ?? http
                    return (entry.body, synthesized)
                } else if http.statusCode == 200 {
                    let etag = trimmedHeader(http, name: "ETag")
                    let lastModified = trimmedHeader(http, name: "Last-Modified")
                    let canStore = !forbidsCaching(http) && (etag != nil || lastModified != nil) && data.count <= maxConditionalEntryBytes
                    let newEntry = canStore ? ConditionalEntry(
                        revision: 0,
                        etag: etag,
                        lastModified: lastModified,
                        body: data,
                        headerFields: sanitizedHeaders(from: http),
                        lastUsedSequence: 0
                    ) : nil
                    transportState.withLock { state in
                        guard state.generation == generation else { return }
                        if let newEntry {
                            state.conditional.store(newEntry, for: cacheKey)
                        } else {
                            state.conditional.remove(for: cacheKey)
                        }
                    }
                } else if [401, 403, 404, 410].contains(http.statusCode) {
                    transportState.withLock { state in
                        guard state.generation == generation else { return }
                        state.conditional.remove(for: cacheKey)
                    }
                }
            }

            return (data, http)
        } catch let error as URLError {
            if meansOffline(error) {
                reach?.noteOffline()
            }
            throw ProviderError.unreachable
        } catch let error as ProviderError {
            throw error
        } catch {
            throw ProviderError.unreachable
        }
    }

    static func mapStatus(_ status: Int, retryAfter: String? = nil, provider: Provider, now: Date = .now) -> ProviderError? {
        switch status {
        case 200..<300:
            nil
        case 401, 403:
            .expired(provider.expiredHint)
        case 429:
            .rateLimited(until: retryDate(retryAfter, now: now))
        default:
            .unreachable
        }
    }

    static func retryDate(_ value: String?, now: Date = .now) -> Date? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value), seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)
    }

    static func request(_ url: URL, method: String = "GET", token: String?, headers: [String: String] = [:], body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    static func get(_ url: URL, token: String?, headers: [String: String] = [:], provider: Provider) async throws -> Data {
        try await send(request(url, token: token, headers: headers), provider: provider)
    }

    static func post(_ url: URL, token: String?, headers: [String: String] = [:], body: Data = Data("{}".utf8), provider: Provider) async throws -> Data {
        try await send(request(url, method: "POST", token: token, headers: headers, body: body), provider: provider)
    }

    static func check(_ response: HTTPURLResponse, provider: Provider) throws {
        if let error = mapStatus(
            response.statusCode,
            retryAfter: response.value(forHTTPHeaderField: "Retry-After"),
            provider: provider
        ) {
            throw error
        }
    }

    private static func send(_ request: URLRequest, provider: Provider) async throws -> Data {
        let (data, response) = try await data(for: request)
        try check(response, provider: provider)
        return data
    }
}

enum TokenroomRedirectPolicy {
    static func isSecureEndpoint(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil
        else { return false }
        return true
    }

    static func allows(original: URLRequest?, current: URLRequest?, redirected: URLRequest) -> Bool {
        guard let original, isSecureEndpoint(original.url), isSecureEndpoint(redirected.url) else { return false }
        if sameOrigin(original.url, redirected.url) { return true }
        return [original, current, redirected].compactMap { $0 }.allSatisfy { !mayCarryCredentials($0) }
    }

    private static func sameOrigin(_ first: URL?, _ second: URL?) -> Bool {
        guard let first, let second else { return false }
        return first.host?.lowercased() == second.host?.lowercased()
            && (first.port ?? 443) == (second.port ?? 443)
    }

    private static func mayCarryCredentials(_ request: URLRequest) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        if method != "GET" && method != "HEAD" { return true }
        if request.httpBody != nil || request.httpBodyStream != nil { return true }
        let secretHeaders: Set<String> = ["authorization", "proxy-authorization", "x-api-key", "api-key", "cookie"]
        return (request.allHTTPHeaderFields ?? [:]).contains { secretHeaders.contains($0.key.lowercased()) && !$0.value.isEmpty }
    }
}

final class TokenroomRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(TokenroomRedirectPolicy.allows(original: task.originalRequest, current: task.currentRequest, redirected: request) ? request : nil)
    }
}

protocol ProviderClient: Sendable {
    var provider: Provider { get }
    var fetchBudget: TimeInterval { get }
    func fetch() async -> Result<QuotaSnapshot, ProviderError>
    func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot?
    func credentialsChanged()
}

extension ProviderClient {
    var fetchBudget: TimeInterval { TokenroomHTTP.fetchBudget }

    func fetchWithinBudget(_ budget: TimeInterval? = nil, reach: TokenroomHTTP.Reach? = nil, onWorkFinished: (@Sendable (Result<QuotaSnapshot, ProviderError>) -> Void)? = nil) async -> Result<QuotaSnapshot, ProviderError> {
        let limit = min(budget ?? fetchBudget, fetchBudget)
        return await TimeLimit.run(limit, otherwise: .failure(.unreachable)) {
            let result = await TokenroomHTTP.$reach.withValue(reach) { await self.fetch() }
            onWorkFinished?(result)
            return result
        }
    }

    func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot? {
        nil
    }

    func credentialsChanged() {}
}

enum TimeLimit {
    static func run<T: Sendable>(_ seconds: TimeInterval, otherwise fallback: T, _ work: @escaping @Sendable () async -> T) async -> T {
        let answer = FirstAnswer<T>()
        let worker = Task.detached(priority: .userInitiated) { answer.give(await work()) }
        let deadline = timer(after: seconds) { answer.give(fallback) }
        let result = await withTaskCancellationHandler {
            await answer.wait()
        } onCancel: {
            answer.give(fallback)
        }
        deadline.cancel()
        worker.cancel()
        return result
    }

    static func pause(_ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        let end = FirstAnswer<Void>()
        let timer = timer(after: seconds) { end.give(()) }
        await withTaskCancellationHandler {
            await end.wait()
        } onCancel: {
            end.give(())
        }
        timer.cancel()
        try Task.checkCancellation()
    }

    private static func timer(after seconds: TimeInterval, _ fire: @escaping @Sendable () -> Void) -> any DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + max(0, seconds))
        timer.setEventHandler(handler: fire)
        timer.resume()
        return timer
    }
}

private final class FirstAnswer<T: Sendable>: Sendable {
    private struct State {
        var answer: T?
        var waiting: CheckedContinuation<T, Never>?
        var isGiven = false
    }

    private let state = Mutex(State())

    func give(_ answer: T) {
        let waiting: CheckedContinuation<T, Never>? = state.withLock { state in
            guard !state.isGiven else { return nil }
            state.isGiven = true
            guard let waiting = state.waiting else {
                state.answer = answer
                return nil
            }
            state.waiting = nil
            return waiting
        }
        waiting?.resume(returning: answer)
    }

    func wait() async -> T {
        await withCheckedContinuation { continuation in
            let ready: T? = state.withLock { state in
                if let answer = state.answer { return answer }
                state.waiting = continuation
                return nil
            }
            if let ready {
                continuation.resume(returning: ready)
            }
        }
    }
}
