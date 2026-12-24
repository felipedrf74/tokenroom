import Foundation
import Synchronization
import WatchConnectivity
import XCTest
@testable import TokenroomMobile

final class WatchLinkTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach { UserDefaults(suiteName: $0)?.removePersistentDomain(forName: $0) }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let name = "tokenroom.tests.\(Self.self).\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func makeCache(used: Double, at date: Date) -> ReadingCache {
        let provider = RelayProvider(
            id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: "live",
            checkedAt: date, fetchedAt: date, primaryWindowID: "weekly",
            windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: date.addingTimeInterval(3 * 86_400))]
        )
        return ReadingCache(savedAt: date, isSample: false, items: [ReadingCache.Item(provider: provider, source: "Mac")])
    }

    private func waitUntil(_ limit: Duration = .seconds(5), _ condition: @Sendable () -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testWatchHandoverHoldsBackgroundTaskUntilDeferredSendCompletes() async throws {
        let defaults = makeDefaults()
        let cacheURL = try makeFolder().appendingPathComponent(ReadingCache.fileName)
        let events = Mutex<[String]>([])
        let storedReadings = Mutex<Data?>(nil)
        let sendGate = DispatchSemaphore(value: 0)
        let sendEntered = Mutex(false)
        let replyGate = AsyncGate()

        let session = WatchLink.Session(
            isSupported: { true },
            activationState: { .activated },
            isPaired: { true },
            isWatchAppInstalled: { true },
            applicationContext: {
                storedReadings.withLock { data in
                    data.map { [WatchHandoff.readingsKey: $0] } ?? [:]
                }
            },
            receivedApplicationContext: { WatchHandoff.watchCapabilitiesContext },
            updateApplicationContext: { context in
                events.withLock { $0.append("send-start") }
                sendEntered.withLock { $0 = true }
                sendGate.wait()
                let data = context[WatchHandoff.readingsKey] as? Data
                storedReadings.withLock { $0 = data }
                events.withLock { $0.append("send-end") }
            },
            activate: { _ in }
        )

        let link = WatchLink(session: session, defaults: defaults, cacheURL: cacheURL)
        let refreshStarted = Mutex(false)
        let cache1 = makeCache(used: 42, at: now)
        link.refreshReadings = {
            refreshStarted.withLock { $0 = true }
            await replyGate.wait()
            return cache1
        }

        let replyReceived = Mutex(false)
        link.handleIncomingMessage(WatchHandoff.refreshReadingsMessage) { _ in
            events.withLock { $0.append("reply") }
            replyReceived.withLock { $0 = true }
        }
        try await waitUntil { refreshStarted.withLock { $0 } }

        let finished = Mutex(false)
        link.send(cache1) {
            events.withLock { $0.append("finished") }
            finished.withLock { $0 = true }
        }

        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(sendEntered.withLock { $0 }, "Send must stay deferred while reply refresh is in flight")
        XCTAssertFalse(finished.withLock { $0 }, "Background task completion must wait for the deferred send")

        await replyGate.open()
        try await waitUntil { sendEntered.withLock { $0 } }
        XCTAssertFalse(finished.withLock { $0 }, "Background task completion must wait until updateApplicationContext returns")

        sendGate.signal()
        try await waitUntil { finished.withLock { $0 } && replyReceived.withLock { $0 } }

        let log = events.withLock { $0 }
        let sendEnd = try XCTUnwrap(log.firstIndex(of: "send-end"))
        let finishedIndex = try XCTUnwrap(log.firstIndex(of: "finished"))
        XCTAssertLessThan(sendEnd, finishedIndex, "Background task must end only after the deferred send completes")
    }

    func testWatchHandoverSerializesConcurrentFlushesWithoutOverlappingSends() async throws {
        let defaults = makeDefaults()
        let cacheURL = try makeFolder().appendingPathComponent(ReadingCache.fileName)
        let activeSessionCalls = Mutex(0)
        let maxConcurrentSessionCalls = Mutex(0)
        let sendPayloads = Mutex<[Double]>([])
        let storedReadings = Mutex<Data?>(nil)
        let firstSendEntered = Mutex(false)
        let firstSendGate = DispatchSemaphore(value: 0)

        let session = WatchLink.Session(
            isSupported: { true },
            activationState: { .activated },
            isPaired: { true },
            isWatchAppInstalled: { true },
            applicationContext: {
                let current = activeSessionCalls.withLock { count -> Int in
                    count += 1
                    return count
                }
                maxConcurrentSessionCalls.withLock { $0 = max($0, current) }
                let value: [String: Any] = storedReadings.withLock { data in
                    data.map { [WatchHandoff.readingsKey: $0] } ?? [:]
                }
                activeSessionCalls.withLock { $0 -= 1 }
                return value
            },
            receivedApplicationContext: { WatchHandoff.watchCapabilitiesContext },
            updateApplicationContext: { context in
                let current = activeSessionCalls.withLock { count -> Int in
                    count += 1
                    return count
                }
                maxConcurrentSessionCalls.withLock { $0 = max($0, current) }
                let isFirst = firstSendEntered.withLock { entered -> Bool in
                    if !entered {
                        entered = true
                        return true
                    }
                    return false
                }
                if isFirst {
                    firstSendGate.wait()
                } else {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                let data = context[WatchHandoff.readingsKey] as? Data
                storedReadings.withLock { $0 = data }
                if let decoded = WatchHandoff.payload(in: context)?.cache.items.first?.provider.windows.first?.used {
                    sendPayloads.withLock { $0.append(decoded) }
                }
                activeSessionCalls.withLock { $0 -= 1 }
            },
            activate: { _ in }
        )

        let link = WatchLink(session: session, defaults: defaults, cacheURL: cacheURL)
        let finishedCount = Mutex(0)
        let cache1 = makeCache(used: 42, at: now)
        let cache2 = makeCache(used: 73, at: now.addingTimeInterval(60))

        link.send(cache1) { finishedCount.withLock { $0 += 1 } }
        try await waitUntil { firstSendEntered.withLock { $0 } }

        let group = DispatchGroup()
        let concurrentQueue = DispatchQueue.global(qos: .userInitiated)
        for _ in 0..<4 {
            group.enter()
            concurrentQueue.async {
                link.triggerWatchStateDidChange()
                group.leave()
            }
            group.enter()
            concurrentQueue.async {
                link.triggerDidReceiveApplicationContext()
                group.leave()
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        firstSendGate.signal()

        await withCheckedContinuation { continuation in
            group.notify(queue: .global()) { continuation.resume() }
        }
        try await waitUntil { finishedCount.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(maxConcurrentSessionCalls.withLock { $0 }, 1, "All Watch handover work must serialize on one queue")
        XCTAssertEqual(sendPayloads.withLock { $0 }, [42], "Concurrent delegate callbacks must not reset delivery state mid-send and resend")

        link.send(cache2) { finishedCount.withLock { $0 += 1 } }
        try await waitUntil { finishedCount.withLock { $0 } == 2 }
        XCTAssertEqual(sendPayloads.withLock { $0 }, [42, 73], "Latest reading cache must be delivered cleanly")
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}
