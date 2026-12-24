import Foundation
import Synchronization

final class CodexSessionCache: Sendable {
    typealias Read = @Sendable (_ file: URL, _ offset: Int, _ count: Int) -> Data?

    private struct Identity: Hashable {
        var device: dev_t
        var inode: ino_t
    }

    private struct Session {
        var size: Int
        var modified: Date
        var account: String?
        var end = 0
        var edge = Data()
        var complete: CodexSessionReading?
        var unfinished: CodexSessionReading?
        var reading: CodexSessionReading? { unfinished ?? complete }
    }

    private static let edgeBytes = 64
    private let sessions = Mutex<[Identity: Session]>([:])
    private let read: Read

    init(read: @escaping Read = CodexSessionReader.bytes(of:from:count:)) {
        self.read = read
    }

    func readings(from files: [URL]) -> [CodexSessionReading] {
        let known = sessions.withLock { $0 }
        var seen: [Identity: Session] = [:]
        for file in files {
            guard let (identity, size, modified) = Self.facts(file), seen[identity] == nil else { continue }
            seen[identity] = session(file, size: size, modified: modified, known: known[identity])
        }
        let result = seen
        sessions.withLock { $0 = result }
        return result.values.compactMap(\.reading)
    }

    private func session(_ file: URL, size: Int, modified: Date, known: Session?) -> Session? {
        if let known, known.size == size, known.modified == modified { return known }
        if let known, let next = appended(file, size: size, modified: modified, to: known) { return next }
        guard let head = read(file, 0, CodexSessionReader.headBytes) else { return nil }
        var session = Session(size: size, modified: modified, account: CodexSessionReader.account(inHead: head))
        guard session.account != nil else { return session }
        let start = max(0, size - CodexSessionReader.tailBytes)
        guard let data = read(file, start, size - start) else { return nil }
        take(data, from: start, into: &session)
        return session
    }

    private func appended(_ file: URL, size: Int, modified: Date, to known: Session) -> Session? {
        guard known.account != nil, !known.edge.isEmpty, size >= known.end, size - known.end <= CodexSessionReader.tailBytes else { return nil }
        let start = known.end - known.edge.count
        guard let data = read(file, start, size - start), data.prefix(known.edge.count) == known.edge else { return nil }
        var session = known
        session.size = size
        session.modified = modified
        take(data, from: start, into: &session)
        return session
    }

    private func take(_ data: Data, from start: Int, into session: inout Session) {
        guard let account = session.account else { return }
        guard let newline = data.lastIndex(of: UInt8(ascii: "\n")) else {
            session.unfinished = CodexSessionReader.lastReading(in: data, account: account)
            return
        }
        let full = data[...newline]
        session.unfinished = CodexSessionReader.lastReading(in: data[data.index(after: newline)...], account: account)
        if let reading = CodexSessionReader.lastReading(in: full, account: account) { session.complete = reading }
        session.end = start + full.count
        session.edge = Data(full.suffix(Self.edgeBytes))
    }

    private static func facts(_ file: URL) -> (Identity, size: Int, modified: Date)? {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return (Identity(device: info.st_dev, inode: info.st_ino), Int(info.st_size), Date(timeIntervalSince1970: modified))
    }
}
