import Foundation

struct RetryWait: Codable, Equatable, Sendable {
    var until: Date
    var recordedAt: Date

    func end(at now: Date) -> Date? {
        recordedAt <= now && until.timeIntervalSince(recordedAt) <= ProviderStatus.longestRetry + 1 ? until : nil
    }

    func holds(at now: Date) -> Bool {
        end(at: now).map { now < $0 } ?? false
    }
}

struct ProviderWaits: Equatable {
    private struct Saved: Codable, Equatable {
        var wait: RetryWait
        var login: String
    }

    private var waits: [String: Saved] = [:]

    init() {}

    init(data: Data?) {
        waits = data.flatMap { try? JSONDecoder().decode([String: Saved].self, from: $0) } ?? [:]
    }

    var data: Data? {
        waits.isEmpty ? nil : try? JSONEncoder().encode(waits)
    }

    func holding(at now: Date, login: (Provider) -> String?) -> [Provider: RetryWait] {
        var held: [Provider: RetryWait] = [:]
        for (key, saved) in waits where saved.wait.holds(at: now) {
            guard let provider = Provider(rawValue: key), let login = login(provider), TokenroomHTTP.sha256Hex(login) == saved.login else { continue }
            held[provider] = saved.wait
        }
        return held
    }

    mutating func record(_ provider: Provider, _ wait: RetryWait?, login: String?) {
        guard wait == nil || waits[provider.rawValue]?.wait != wait else { return }
        guard let wait, let login else {
            waits[provider.rawValue] = nil
            return
        }
        waits[provider.rawValue] = Saved(wait: wait, login: TokenroomHTTP.sha256Hex(login))
    }
}
