import Foundation
import XCTest
@testable import Tokenroom

/// P0 Invariants #4 & #5 (AGENTS.md):
/// - Mac in-place renewal only touches Claude, Grok Build, and Codex; iPhone never allows Claude sign-in.
/// - Zero canary PII, emails, tokens, or personal paths leak into snapshots, caches, alerts, relay envelopes, or Watch handoffs.
final class CredentialIsolationAndRedactionTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    func testPhoneConnectProductionAllowlistNeverIncludesClaude() {
        XCTAssertFalse(PhoneConnect.productionAllowlist.contains(.claude), "Anthropic terms bar iPhone Claude sign-in")
        XCTAssertEqual(PhoneConnect.productionAllowlist, [.openai, .grok, .cursor, .grokBot])
    }

    private func jsonStrings(in data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
        var values: [String] = []
        var stack: [Any] = [root]
        while let current = stack.popLast() {
            if let str = current as? String {
                values.append(str)
            } else if let dict = current as? [String: Any] {
                for (key, value) in dict {
                    values.append(key)
                    stack.append(value)
                }
            } else if let array = current as? [Any] {
                stack.append(contentsOf: array)
            }
        }
        return values
    }

    private func surfaceContainsCanary(_ canary: String, rawText: String, jsonData: Data?) -> Bool {
        if rawText.contains(canary) { return true }
        if let jsonData, jsonStrings(in: jsonData).contains(where: { $0.contains(canary) }) { return true }
        return false
    }

    func testCanarySecretsAndPIIAreNeverSerializedIntoCachesRelayAlertsOrWatchHandoff() throws {
        let canaries = [
            "canary-person@private.invalid",
            "sk-ant-canary-0123456789abcdef",
            "eyJcanaryHeader.eyJcanaryPayload.canarySig",
            "ghp_canaryToken0123456789ABCDEF",
            "xai-canarySecret0123456789",
            "user_canary_id_999",
            "/Users/canaryperson/.codex/auth.json",
        ]

        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Feed synthetic provider payloads containing canary identity/secret fields through real parsers
        // and verify none of those canary fields survive into QuotaSnapshot or downstream serialized payloads.
        let copilotPayload = Data("""
        {
          "copilot_plan": "pro",
          "access_type_sku": "pro_monthly",
          "login": "\(canaries[5])",
          "email": "\(canaries[0])",
          "token": "\(canaries[3])",
          "quota_reset_date_utc": "2026-12-20T00:00:00Z",
          "quota_snapshots": {
            "premium_interactions": {
              "entitlement": 300,
              "remaining": 150,
              "percent_remaining": 50.0,
              "unlimited": false
            }
          }
        }
        """.utf8)
        let copilotSnapshot = try CopilotParser.snapshot(from: copilotPayload)

        let claudePayload = Data("""
        {
          "email": "\(canaries[0])",
          "access_token": "\(canaries[1])",
          "account_id": "\(canaries[5])",
          "five_hour": { "utilization": 42.0, "resets_at": "2026-12-05T15:00:00Z" },
          "seven_day": { "utilization": 65.0, "resets_at": "2026-12-10T00:00:00Z" }
        }
        """.utf8)
        let claudeSnapshot = try ClaudeParser.snapshot(from: claudePayload)

        let openaiPayload = Data("""
        {
          "email": "\(canaries[0])",
          "token": "\(canaries[2])",
          "path": "\(canaries[6])",
          "plan_type": "pro",
          "rate_limit": {
            "primary_window": { "used_percent": 35, "reset_at": 1800018000, "limit_window_seconds": 18000 },
            "secondary_window": { "used_percent": 55, "reset_at": 1800500000, "limit_window_seconds": 604800 }
          }
        }
        """.utf8)
        let openaiSnapshot = try OpenAIParser.snapshot(from: openaiPayload)

        // 1. SnapshotCache (snapshots.json)
        let folder = try makeFolder()
        let cache = SnapshotCache(directory: folder)
        cache.save([.copilot: copilotSnapshot, .claude: claudeSnapshot, .openai: openaiSnapshot])
        let snapshotCacheBytes = try Data(contentsOf: folder.appendingPathComponent("snapshots.json"))

        // 2. RelayEnvelope
        let relayProviders = [
            RelayProvider(provider: .copilot, status: .live(copilotSnapshot), checkedAt: now),
            RelayProvider(provider: .claude, status: .live(claudeSnapshot), checkedAt: now),
            RelayProvider(provider: .openai, status: .live(openaiSnapshot), checkedAt: now),
        ]
        let envelope = RelayEnvelope(producer: "mac-test", appVersion: "2.6.9", checkedAt: now, providers: relayProviders)
        let envelopeBytes = try RelayEnvelope.encoder.encode(envelope)

        // 3. ReadingCache
        let readingCache = ReadingCache(
            savedAt: now,
            isSample: false,
            items: relayProviders.map { ReadingCache.Item(provider: $0, source: "Mac", origin: .mac) }
        )
        let readingCacheURL = folder.appendingPathComponent(ReadingCache.fileName)
        try readingCache.save(to: readingCacheURL)
        let readingCacheBytes = try Data(contentsOf: readingCacheURL)

        // 4. WatchHandoff (both legacy JSON and raw decompressed TRZ1 wire JSON)
        let legacyWatchBytes = try XCTUnwrap(WatchHandoff.encodedReadings(readingCache, format: .legacyJSON)?.data)
        let compressedWatchBytes = try XCTUnwrap(WatchHandoff.encodedReadings(readingCache, format: .compactZlib)?.data)
        XCTAssertTrue(compressedWatchBytes.starts(with: WatchHandoff.compressedMagic), "Expected TRZ1 header on compressed Watch payload")
        let decompressedWatchBytes = try XCTUnwrap(
            WatchHandoff.decompressedWireJSON(compressedWatchBytes),
            "Compressed Watch payload must decompress directly to raw wire JSON before redaction scan"
        )

        // Positive self-check: compress raw TRZ1 JSON with both email and slash-escaped path canaries
        // in an unreferenced providers entry (which ReadingCache reconstruction discards) and verify
        // our scanner catches both (including JSON-escaped `\/` paths).
        var wireObject = try XCTUnwrap(JSONSerialization.jsonObject(with: decompressedWatchBytes) as? [String: Any])
        var providers = wireObject["providers"] as? [[String: Any]] ?? []
        providers.append([
            "id": "unreferenced-canary",
            "name": canaries[6],
            "shortName": "Canary",
            "monogram": "C",
            "tint": "#000000",
            "state": "live",
            "plan": canaries[0],
            "windows": [],
        ])
        wireObject["providers"] = providers
        let syntheticWireJSON = try JSONSerialization.data(withJSONObject: wireObject)
        let syntheticTRZ1 = WatchHandoff.compressedMagic + (try (syntheticWireJSON as NSData).compressed(using: .zlib) as Data)
        let reconstructed = try XCTUnwrap(WatchHandoff.decodeReadings(syntheticTRZ1))
        let reconstructedData = try RelayEnvelope.encoder.encode(reconstructed)
        let reconstructedText = String(decoding: reconstructedData, as: UTF8.self)
        XCTAssertFalse(surfaceContainsCanary(canaries[0], rawText: reconstructedText, jsonData: reconstructedData), "Reconstruction drops unreferenced wire providers")
        XCTAssertFalse(surfaceContainsCanary(canaries[6], rawText: reconstructedText, jsonData: reconstructedData), "Reconstruction drops unreferenced wire path canary")
        let rawScanned = try XCTUnwrap(WatchHandoff.decompressedWireJSON(syntheticTRZ1))
        let rawScannedText = String(decoding: rawScanned, as: UTF8.self)
        XCTAssertTrue(
            surfaceContainsCanary(canaries[0], rawText: rawScannedText, jsonData: rawScanned),
            "Raw decompressed TRZ1 scanner must detect email canary even in fields dropped by ReadingCache reconstruction"
        )
        XCTAssertTrue(
            surfaceContainsCanary(canaries[6], rawText: rawScannedText, jsonData: rawScanned),
            "Raw decompressed TRZ1 scanner must detect slash-escaped path canary even when JSON escapes '/' as '\\/'"
        )

        // 5. Error log class must never echo arbitrary message strings or secrets
        let errorClasses = [
            ProviderError.signedOut("Failed reading \(canaries[6]) for \(canaries[0]) with \(canaries[4])").logClass,
            ProviderError.expired("Account \(canaries[5]) token \(canaries[1])").logClass,
            ProviderError.notEntitled("Account \(canaries[5]) token \(canaries[1])").logClass,
            ProviderError.unreachable.logClass,
            ProviderError.parse.logClass,
        ].joined(separator: "\n")

        let surfaces: [(String, String, Data?)] = [
            ("snapshots.json", String(decoding: snapshotCacheBytes, as: UTF8.self), snapshotCacheBytes),
            ("RelayEnvelope", String(decoding: envelopeBytes, as: UTF8.self), envelopeBytes),
            ("ReadingCache", String(decoding: readingCacheBytes, as: UTF8.self), readingCacheBytes),
            ("WatchHandoff.legacy", String(decoding: legacyWatchBytes, as: UTF8.self), legacyWatchBytes),
            ("WatchHandoff.compressed.decompressed", String(decoding: decompressedWatchBytes, as: UTF8.self), decompressedWatchBytes),
            ("ProviderError.logClass", errorClasses, nil),
        ]

        for (surface, text, jsonData) in surfaces {
            for canary in canaries {
                XCTAssertFalse(
                    surfaceContainsCanary(canary, rawText: text, jsonData: jsonData),
                    "Canary secret/PII '\(canary)' leaked into \(surface)"
                )
            }
        }
    }
}
