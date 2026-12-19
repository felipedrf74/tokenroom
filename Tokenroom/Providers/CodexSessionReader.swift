import Foundation

struct CodexSessionReading: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        var minutes: Int
        var used: Double
        var resetsAt: Date?

        func matches(_ window: QuotaWindow) -> Bool {
            let seconds = Double(minutes) * 60
            let kind = OpenAIParser.windowKind(seconds: seconds)
            return kind != .pool && window.kind == kind && window.id == kind.rawValue &&
                (window.windowSeconds == nil || window.windowSeconds == seconds)
        }
    }

    var at: Date
    var plan: String
    var account: String
    var windows: [Window]

    func alreadyApplied(to snapshot: QuotaSnapshot?) -> Bool {
        guard let snapshot, snapshot.planLabel?.lowercased().contains(plan.lowercased()) != false else { return false }
        if snapshot.fetchedAt >= at { return true }
        return !windows.isEmpty && windows.allSatisfy { update in
            guard let window = snapshot.windows.first(where: update.matches) else { return false }
            return (window.observedAt ?? snapshot.fetchedAt) >= at
        }
    }

    func merged(into previous: QuotaSnapshot?) -> QuotaSnapshot? {
        guard var next = previous, at > next.fetchedAt else { return nil }
        if let label = next.planLabel, !label.lowercased().contains(plan.lowercased()) { return nil }
        var covered = Set<String>()
        for window in windows {
            guard let index = next.windows.firstIndex(where: window.matches) else { continue }
            if next.windows[index].applyObservation(used: window.used, reset: window.resetsAt, at: at,
                                                    source: "codexSession", fetchedAt: next.fetchedAt) {
                covered.insert(next.windows[index].id)
            }
        }
        guard !covered.isEmpty, let headline = next.windows.first else { return nil }
        next.usedPercent = headline.usedPercent
        next.resetsAt = headline.resetsAt
        if Set(next.windows.map(\.id)).isSubset(of: covered), alreadyApplied(to: next) { next.fetchedAt = at }
        return next
    }
}

enum CodexSessionReader {
    static func reconciling(_ direct: QuotaSnapshot, with previous: QuotaSnapshot) -> QuotaSnapshot {
        guard previous.planLabel == direct.planLabel else { return direct }
        var result = direct
        for index in result.windows.indices {
            let current = result.windows[index]
            guard let local = previous.windows.first(where: { $0.id == current.id && $0.kind == current.kind && $0.windowSeconds == current.windowSeconds }),
                  local.observationSource == "codexSession", let at = local.observedAt, at > direct.fetchedAt,
                  local.resetsAt.map({ $0 > direct.fetchedAt }) != false else { continue }
            result.windows[index] = local
        }
        if let first = result.windows.first {
            result.usedPercent = first.usedPercent
            result.resetsAt = first.resetsAt
        }
        if !result.windows.isEmpty, result.windows.allSatisfy({ $0.observedAt != nil }) {
            result.fetchedAt = max(result.fetchedAt, previous.fetchedAt)
        }
        return result
    }

    static let tailBytes = 256 * 1024
    static let maxAge: TimeInterval = 15 * 60

    static func reading(in sessions: URL, changed: [URL] = [], account: String?, now: Date = .now) -> CodexSessionReading? {
        guard let account, !account.isEmpty else { return nil }
        let candidates = changed + newestSessions(in: sessions, limit: 3)
        let readings = candidates.compactMap { reading(from: $0) }
            .filter { $0.account == account && (-60..<maxAge).contains(now.timeIntervalSince($0.at)) }
        return readings.max { $0.at < $1.at }
    }

    static func account(in file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 * 1024),
              let first = head.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first,
              let root = try? JSONSerialization.jsonObject(with: Data(first)) as? [String: Any],
              root["type"] as? String == "session_meta",
              let payload = root["payload"] as? [String: Any] else { return nil }
        return payload["creator_account_id"] as? String
    }

    static func newestSession(in sessions: URL) -> URL? {
        newestSessions(in: sessions, limit: 1).first
    }

    static func newestSessions(in sessions: URL, limit: Int) -> [URL] {
        let manager = FileManager.default
        var found: [(URL, Date)] = []
        func newest(_ folder: URL) -> [URL] {
            let names = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.filter { Int($0) != nil }.sorted { (Int($0) ?? 0) > (Int($1) ?? 0) }.map { folder.appendingPathComponent($0, isDirectory: true) }
        }
        for year in newest(sessions).prefix(2) {
            for month in newest(year).prefix(2) {
                for day in newest(month).prefix(2) {
                    let files = ((try? manager.contentsOfDirectory(at: day, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                        .filter { $0.pathExtension == "jsonl" }
                    found += files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                    if found.count >= limit { return found.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0) }
                }
            }
        }
        return found.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    static func reading(from file: URL) -> CodexSessionReading? {
        guard let account = account(in: file), let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        let marker = Data("\"rate_limits\"".utf8)
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() where line.range(of: marker) != nil {
            if let reading = parse(Data(line), account: account) { return reading }
        }
        return nil
    }

    static func parse(_ line: Data, account: String) -> CodexSessionReading? {
        guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = root["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any],
              let stamp = root["timestamp"] as? String, let at = timestamp(stamp) else { return nil }
        guard limits["limit_id"] as? String == "codex", let plan = limits["plan_type"] as? String, !plan.isEmpty else { return nil }
        let windows = ["primary", "secondary"].compactMap { key -> CodexSessionReading.Window? in
            guard let window = limits[key] as? [String: Any],
                  let used = JSONFlex.number(window["used_percent"]), used.isFinite,
                  let minutes = JSONFlex.number(window["window_minutes"]).flatMap({ Int(exactly: $0) }) else { return nil }
            let seconds = Double(minutes) * 60
            let resets = JSONFlex.date(window["resets_at"])
            guard OpenAIParser.windowKind(seconds: seconds) != .pool,
                  OpenAIParser.isActive(window["is_active"] as? Bool, seconds: seconds, used: used, reset: resets) else { return nil }
            return .init(minutes: minutes, used: JSONFlex.clampPercent(used), resetsAt: resets)
        }
        guard !windows.isEmpty else { return nil }
        return CodexSessionReading(at: at, plan: plan, account: account, windows: windows)
    }

    private static func timestamp(_ text: String) -> Date? {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
