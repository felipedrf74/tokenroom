import Synchronization
import XCTest
@testable import Tokenroom

final class CodexSessionCacheTests: XCTestCase {
    private final class Reads: Sendable {
        private let log = Mutex<[(file: String, bytes: Int)]>([])

        func read(_ file: URL, _ offset: Int, _ count: Int) -> Data? {
            let data = CodexSessionReader.bytes(of: file, from: offset, count: count)
            log.withLock { $0.append((file.lastPathComponent, data?.count ?? 0)) }
            return data
        }

        func take() -> [(file: String, bytes: Int)] {
            log.withLock { reads in
                defer { reads = [] }
                return reads
            }
        }
    }

    private func makeSessions() throws -> (sessions: URL, day: URL) {
        let sessions = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: sessions) }
        let day = sessions.appendingPathComponent("2026/11/29", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        return (sessions, day)
    }

    private func meta(_ account: String = "acct-test") -> String {
        #"{"type":"session_meta","payload":{"creator_account_id":""# + account + "\"}}\n"
    }

    private func turn(_ used: Int, at date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return #"{"timestamp":"\#(formatter.string(from: date))","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used),"window_minutes":10080,"resets_at":\#(Int(date.timeIntervalSince1970) + 86_400)},"plan_type":"pro"}}}"# + "\n"
    }

    private func chat(_ bytes: Int) -> String {
        #"{"type":"response_item","payload":{"text":""# + String(repeating: "x", count: bytes) + "\"}}\n"
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func testOnlyTheAppendedPartOfTheChangedSessionIsRead() throws {
        let (sessions, day) = try makeSessions()
        let now = Date()
        let files = try ["a", "b", "c", "d"].enumerated().map { index, name in
            let file = day.appendingPathComponent("rollout-\(name).jsonl")
            try Data((meta() + chat(400_000) + turn(10 + index, at: now.addingTimeInterval(-600))).utf8).write(to: file)
            return file
        }
        let reads = Reads()
        let cache = CodexSessionCache(read: reads.read)
        XCTAssertNotNil(CodexSessionReader.reading(in: sessions, changed: [files[0]], account: "acct-test", cache: cache, now: now))
        _ = reads.take()

        let added = chat(2_000) + turn(47, at: now.addingTimeInterval(-5))
        try append(added, to: files[0])
        let reading = CodexSessionReader.reading(in: sessions, changed: [files[0]], account: "acct-test", cache: cache, now: now)
        XCTAssertEqual(reading?.windows.first?.used, 47)
        let round = reads.take()
        XCTAssertEqual(round.map(\.file), ["rollout-a.jsonl"], "The sessions nobody wrote to aren't opened")
        XCTAssertEqual(round.map(\.bytes), [added.utf8.count + 64])

        XCTAssertEqual(CodexSessionReader.reading(in: sessions, changed: [files[0]], account: "acct-test", cache: cache, now: now), reading)
        XCTAssertTrue(reads.take().isEmpty)
        XCTAssertNil(CodexSessionReader.reading(in: sessions, changed: [files[0]], account: "acct-other", cache: cache, now: now),
                     "The account is compared on every reading")
        XCTAssertNil(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now.addingTimeInterval(CodexSessionReader.maxAge)),
                     "So is the age")
    }

    func testOneFileUnderTwoPathsIsReadOnce() throws {
        let (sessions, day) = try makeSessions()
        let now = Date()
        let file = day.appendingPathComponent("rollout-a.jsonl")
        try Data((meta() + turn(20, at: now)).utf8).write(to: file)
        let link = sessions.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: day)
        let reads = Reads()
        let cache = CodexSessionCache(read: reads.read)
        XCTAssertNotNil(CodexSessionReader.reading(in: sessions, changed: [link.appendingPathComponent("rollout-a.jsonl")], account: "acct-test", cache: cache, now: now))
        XCTAssertEqual(reads.take().count, 2, "Its first line and its end")
    }

    func testASessionRewrittenInPlaceIsReadAgainFromTheStart() throws {
        let (sessions, day) = try makeSessions()
        let now = Date()
        let file = day.appendingPathComponent("rollout-a.jsonl")
        try Data((meta() + turn(20, at: now.addingTimeInterval(-60))).utf8).write(to: file)
        let cache = CodexSessionCache()
        XCTAssertNotNil(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((meta("acct-other") + chat(900) + turn(80, at: now.addingTimeInterval(-10))).utf8))
        try handle.close()
        XCTAssertNil(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now))
        XCTAssertEqual(CodexSessionReader.reading(in: sessions, account: "acct-other", cache: cache, now: now)?.windows.first?.used, 80)

        try FileManager.default.removeItem(at: file)
        XCTAssertNil(CodexSessionReader.reading(in: sessions, changed: [file], account: "acct-other", cache: cache, now: now))
    }

    func testAReadingWhoseLineWasCutFromTheFileIsForgotten() throws {
        let (sessions, day) = try makeSessions()
        let now = Date()
        let file = day.appendingPathComponent("rollout-a.jsonl")
        let kept = meta() + turn(20, at: now.addingTimeInterval(-60))
        try Data((kept + turn(50, at: now.addingTimeInterval(-10)).dropLast()).utf8).write(to: file)
        let cache = CodexSessionCache()
        XCTAssertEqual(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now)?.windows.first?.used, 50,
                       "A whole line counts before its line break is written")
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(kept.utf8.count))
        XCTAssertEqual(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now)?.windows.first?.used, 20,
                       "Back to the last line still in the file")
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(chat(900).utf8))
        XCTAssertEqual(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now)?.windows.first?.used, 20)
    }

    func testAReadThatFailedIsTriedAgainThoughTheFileDidNotChange() throws {
        let (sessions, day) = try makeSessions()
        let now = Date()
        let file = day.appendingPathComponent("rollout-a.jsonl")
        try Data((meta() + chat(400_000) + turn(42, at: now.addingTimeInterval(-5))).utf8).write(to: file)
        for failing in 1...2 {
            let reads = Mutex(0)
            let cache = CodexSessionCache { file, offset, count in
                let read = reads.withLock { $0 += 1; return $0 }
                return read == failing ? nil : CodexSessionReader.bytes(of: file, from: offset, count: count)
            }
            XCTAssertNil(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now))
            XCTAssertEqual(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now)?.windows.first?.used, 42)
        }
    }

    func testAFailedReadOfTheAppendedPartNeverAnswersWithTheOldReading() throws {
        let (sessions, day) = try makeSessions()
        let now = Date()
        let file = day.appendingPathComponent("rollout-a.jsonl")
        try Data((meta() + turn(20, at: now.addingTimeInterval(-60))).utf8).write(to: file)
        let fails = Mutex(false)
        let cache = CodexSessionCache { file, offset, count in
            fails.withLock { $0 } ? nil : CodexSessionReader.bytes(of: file, from: offset, count: count)
        }
        XCTAssertNotNil(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now))
        try append(turn(47, at: now.addingTimeInterval(-5)), to: file)
        fails.withLock { $0 = true }
        XCTAssertNil(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now))
        fails.withLock { $0 = false }
        XCTAssertEqual(CodexSessionReader.reading(in: sessions, account: "acct-test", cache: cache, now: now)?.windows.first?.used, 47)
    }

    func testARememberedSessionAlwaysAnswersLikeAFreshRead() throws {
        let (sessions, day) = try makeSessions()
        let now = Date()
        var random = SystemRandomNumberGenerator()
        let files = ["a", "b", "c"].map { day.appendingPathComponent("rollout-\($0).jsonl") }
        var unwritten = files.map { _ in "" }
        for file in files { try Data().write(to: file) }
        let cache = CodexSessionCache()
        for step in 0..<150 {
            let index = Int.random(in: 0..<3, using: &random)
            let size = (try? files[index].resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var text = unwritten[index] + (size == 0 && unwritten[index].isEmpty ? meta() : "")
            text += Bool.random(using: &random) ? chat(Int.random(in: 1...3_000, using: &random)) : ""
            text += Bool.random(using: &random) ? turn(step % 100, at: now.addingTimeInterval(Double(step - 200))) : ""
            let cut = Bool.random(using: &random) ? text.count : Int.random(in: 0...text.count, using: &random)
            try append(String(text.prefix(cut)), to: files[index])
            unwritten[index] = String(text.dropFirst(cut))
            let kept = CodexSessionReader.reading(in: sessions, changed: [files[index]], account: "acct-test", cache: cache, now: now)
            let fresh = CodexSessionReader.reading(in: sessions, changed: [files[index]], account: "acct-test", now: now)
            XCTAssertEqual(kept, fresh, "Step \(step)")
        }
    }
}
