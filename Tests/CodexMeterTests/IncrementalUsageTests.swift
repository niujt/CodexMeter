import Foundation
import Testing
@testable import CodexMeter

struct IncrementalUsageTests {
    private let now = Date(timeIntervalSince1970: 1_791_000_000)
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0)!
        return result
    }

    @Test func appendRetainsEOFCompletedTurnAndTrailingUsage() async throws {
        let fixture = try fixture()
        try write([token(-100, output: 100), message(-60, role: "user"),
                   token(-50, output: 300), message(-50, role: "assistant", phase: "final_answer")],
                  to: fixture.file)
        let reader = reader(fixture)
        let first = try await reader.load(now: now, codexHome: fixture.root)
        #expect(first.replySpeedSamples.first?.outputTokens == 200)
        #expect(first.topModels.first?.requests == 1)
        #expect(first.topModels.first?.averageTurnSeconds == 10)
        try append("\n" + token(-49, output: 500) + "\n" + event(-49, "task_complete") + "\n", to: fixture.file)
        let grown = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.incrementalFileCount == 1)
        #expect(grown.replySpeedSamples.count == 1)
        #expect(grown.replySpeedSamples.first?.outputTokens == 400)
        #expect(grown.topModels.first?.requests == 1)
        #expect(grown.topModels.first?.averageTurnSeconds == 10)
        #expect(grown == (try await reference(fixture: fixture, at: now)))
    }

    @Test func incompleteFragmentIsReplayedOnceAfterRestart() async throws {
        let fixture = try fixture()
        let next = token(-10, output: 200)
        let cut = next.index(next.startIndex, offsetBy: next.count / 2)
        try write([token(-100, output: 100)], to: fixture.file, newline: true)
        try append(String(next[..<cut]), to: fixture.file)
        let first = try await reader(fixture).load(now: now, codexHome: fixture.root)
        #expect(first.allTime.output == 100)
        try append(String(next[cut...]) + "\n", to: fixture.file)
        let restarted = reader(fixture)
        let grown = try await restarted.load(now: now, codexHome: fixture.root)
        #expect(await restarted.incrementalFileCount == 1)
        #expect(grown.allTime.output == 200)
        #expect(grown.readWarning == nil)
        #expect(grown == (try await reference(fixture: fixture, at: now)))
    }

    @Test func restartResumesAnUnfinishedTurnWithoutPersistingText() async throws {
        let fixture = try fixture()
        try write([token(-100, output: 100), message(-60, role: "user"), token(-50, output: 200)],
                  to: fixture.file, newline: true)
        let first = try await reader(fixture).load(now: now, codexHome: fixture.root)
        #expect(first.replySpeedSamples.isEmpty)
        try append(token(-40, output: 500) + "\n" + event(-40, "task_complete") + "\n", to: fixture.file)
        let restarted = reader(fixture)
        let complete = try await restarted.load(now: now, codexHome: fixture.root)
        #expect(await restarted.incrementalFileCount == 1)
        #expect(complete.replySpeedSamples.first?.outputTokens == 400)
        #expect(complete == (try await reference(fixture: fixture, at: now)))
        let enumerator = try #require(FileManager.default.enumerator(at: fixture.cache, includingPropertiesForKeys: nil))
        for url in enumerator.allObjects.compactMap({ $0 as? URL }) where url.pathExtension == "plist" {
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: Data("PRIVATE_SYNTHETIC_MESSAGE".utf8)) == nil)
        }
    }

    @Test func truncationReplacementAndPrefixRewriteFallBackToFullRead() async throws {
        let fixture = try fixture()
        try write([token(-100, output: 100), token(-50, output: 200)], to: fixture.file, newline: true)
        let reader = reader(fixture)
        _ = try await reader.load(now: now, codexHome: fixture.root)
        let handle = try FileHandle(forWritingTo: fixture.file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((token(-40, output: 50) + "\n").utf8))
        try handle.close()
        let truncated = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.incrementalFileCount == 0)
        #expect(truncated.allTime.output == 50)
        try write([token(-30, output: 700), token(-20, output: 800)], to: fixture.file, newline: true)
        let replacement = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.incrementalFileCount == 0)
        #expect(replacement.allTime.output == 800)
        let rewritten = try FileHandle(forWritingTo: fixture.file)
        try rewritten.write(contentsOf: Data((token(-30, output: 900) + "\n").utf8))
        try rewritten.seekToEnd()
        try rewritten.write(contentsOf: Data((token(-10, output: 1_000) + "\n").utf8))
        try rewritten.close()
        let changed = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.incrementalFileCount == 0)
        #expect(changed == (try await reference(fixture: fixture, at: now)))
    }

    @Test func unchangedFilesReuseDirectoryListingAndAggregateButNewFilesAreDiscovered() async throws {
        let fixture = try fixture()
        try write([token(-100, output: 100)], to: fixture.file, newline: true)
        let reader = reader(fixture)
        let first = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.listedDirectoryCount == 1)
        let warm = try await reader.load(now: now.addingTimeInterval(1), codexHome: fixture.root)
        #expect(first == warm)
        #expect(await reader.listedDirectoryCount == 0)
        #expect(await reader.aggregatedBucketCount == 0)
        #expect(await reader.reusedAggregateCount == 1)
        #expect(await reader.readByteCount == 0)
        try write([token(-90, output: 200)], to: fixture.root.appendingPathComponent("new.jsonl"), newline: true)
        let added = try await reader.load(now: now, codexHome: fixture.root)
        #expect(added.fileCount == 2)
        #expect(await reader.listedDirectoryCount == 1)
        #expect(added == (try await reference(fixture: fixture, at: now)))
        try FileManager.default.moveItem(at: fixture.file, to: fixture.file.appendingPathExtension("saved"))
        let removed = try await reader.load(now: now, codexHome: fixture.root)
        #expect(removed.fileCount == 1)
        #expect(removed == (try await reference(fixture: fixture, at: now)))
    }

    @Test func oneAppendOnlyReprojectsItsOwnHourlyUsageAndQuotaEvents() async throws {
        let fixture = try fixture()
        let reset = now.addingTimeInterval(86_400)
        func sample(_ offset: Double, _ total: Int) -> String {
            line(offset, type: "event_msg", payload: ["type": "token_count",
                "info": ["total_token_usage": ["total_tokens": total, "input_tokens": total]],
                "rate_limits": ["limit_id": "codex", "secondary": ["used_percent": 30,
                    "window_minutes": 10_080, "resets_at": reset.timeIntervalSince1970]]])
        }
        for index in 0..<8 {
            var rows = [line(-100_000, type: "session_meta", payload: ["cwd": "/test/\(index % 2)"])]
            for hour in 0..<24 {
                let offset = Double(hour - 24) * 3600
                rows.append(line(offset, type: "turn_context", payload: ["model": "model-\(hour % 2)"]))
                rows.append(sample(offset, 100 + hour))
            }
            try write(rows, to: fixture.root.appendingPathComponent("history-\(index).jsonl"), newline: true)
        }
        try write([sample(-60, 50)], to: fixture.file, newline: true)
        let reader = reader(fixture)
        _ = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.aggregatedBucketCount >= 192)
        #expect(await reader.aggregatedQuotaEntryCount >= 384)
        try append(sample(-30, 100) + "\n", to: fixture.file)
        let grown = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.reusedAggregateCount == 8)
        #expect(await reader.aggregatedBucketCount <= 2)
        #expect(await reader.aggregatedQuotaEntryCount == 4)
        #expect(grown == (try await reader.load(now: now, codexHome: fixture.root, force: true)))
        #expect(await reader.reusedAggregateCount == 0)
        #expect(await reader.aggregatedQuotaEntryCount >= 384)
        let cutoff = now.addingTimeInterval(-120)
        let filtered = try await reader.load(now: now, codexHome: fixture.root, quotaSince: cutoff)
        #expect(filtered.rateTimeline.first?.tokens == 100)
        #expect(await reader.reusedAggregateCount == 0)
        #expect(filtered == (try await reader.load(now: now, codexHome: fixture.root, force: true, quotaSince: cutoff)))
    }

    @Test func failedRefreshCannotLeaveAnOutdatedProjectionForRecovery() async throws {
        let fixture = try fixture()
        let second = fixture.root.appendingPathComponent("second.jsonl")
        try write([token(-100, output: 100)], to: fixture.file, newline: true)
        try write([token(-80, output: 200)], to: second, newline: true)
        let reader = reader(fixture)
        let first = try await reader.load(now: now, codexHome: fixture.root)
        try write(["broken JSON"], to: fixture.file, newline: true)
        let incomplete = try await reader.load(now: now, codexHome: fixture.root)
        #expect(incomplete.readWarning != nil)
        #expect(incomplete.today == first.today)
        try write([token(-10, output: 400)], to: fixture.file, newline: true)
        let recovered = try await reader.load(now: now, codexHome: fixture.root)
        #expect(recovered.readWarning == nil)
        #expect(recovered.allTime.total == first.allTime.total + 300)
        #expect(recovered == (try await reader.load(now: now, codexHome: fixture.root, force: true)))
    }

    @Test func quotaResetAndFutureCompletionInvalidateAggregateWithoutReparsing() async throws {
        let fixture = try fixture()
        var usage = try JSONSerialization.jsonObject(with: Data(token(-10, output: 100).utf8)) as! [String: Any]
        var payload = usage["payload"] as! [String: Any]
        payload["rate_limits"] = ["limit_id": "codex", "secondary": ["used_percent": 20,
            "window_minutes": 10_080, "resets_at": now.addingTimeInterval(5).timeIntervalSince1970]]
        usage["payload"] = payload
        let quota = String(decoding: try JSONSerialization.data(withJSONObject: usage), as: UTF8.self)
        try write([quota, message(-1, role: "user"), token(1, output: 200), event(1, "task_complete")],
                  to: fixture.file, newline: true)
        let reader = reader(fixture)
        let first = try await reader.load(now: now, codexHome: fixture.root)
        #expect(first.replySpeedSamples.isEmpty)
        let completed = try await reader.load(now: now.addingTimeInterval(2), codexHome: fixture.root)
        #expect(completed.replySpeedSamples.count == 1)
        let reset = try await reader.load(now: now.addingTimeInterval(6), codexHome: fixture.root)
        #expect(reset.mainMenuRate == nil)
        #expect(await reader.parsedFileCount == 0)
        #expect(await reader.reusedAggregateCount == 1)
        #expect(await reader.aggregatedQuotaEntryCount == 0)
        let expected = try await reference(fixture: fixture, at: now.addingTimeInterval(6))
        #expect(reset == expected)
    }

    @Test func futureShortQuotaBecomesVisibleWithoutAnyFileChanges() async throws {
        let fixture = try fixture()
        let reset = now.addingTimeInterval(60)
        let quota = line(5, type: "event_msg", payload: ["type": "token_count", "info": NSNull(),
            "rate_limits": ["limit_id": "codex", "primary": ["used_percent": 35,
                "window_minutes": 300, "resets_at": reset.timeIntervalSince1970]]])
        try write([token(-10, output: 100), quota], to: fixture.file, newline: true)
        let reader = reader(fixture)
        let before = try await reader.load(now: now, codexHome: fixture.root)
        #expect(before.primaryRate == nil)
        let waiting = try await reader.load(now: now.addingTimeInterval(2), codexHome: fixture.root)
        #expect(waiting == before)
        #expect(await reader.reusedAggregateCount == 1)

        let observedAt = now.addingTimeInterval(5)
        let observed = try await reader.load(now: observedAt, codexHome: fixture.root)
        #expect(observed.primaryRate?.usedPercent == 35)
        #expect(observed.primaryRateSampledAt == observedAt)
        #expect(await reader.parsedFileCount == 0)
        #expect(observed == (try await reference(fixture: fixture, at: observedAt)))
    }

    @Test func retryPersistsSummariesFromCancelledRefresh() async throws {
        let fixture = try fixture()
        try write([token(-10, output: 100)], to: fixture.file, newline: true)
        let reader = reader(fixture)
        let interrupted = Task {
            try await reader.loadWithActivity(now: now, codexHome: fixture.root, onFileProgress: { checked, total in
                if checked == total { withUnsafeCurrentTask { $0?.cancel() } }
            }, onActivity: nil)
        }
        await #expect(throws: CancellationError.self) { try await interrupted.value }
        #expect(await reader.parsedFileCount == 1)
        #expect(await reader.persistedSummaryCount == 0)

        let retried = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.parsedFileCount == 0)
        #expect(await reader.persistedSummaryCount == 1)
        let restarted = CodexUsageReader(calendar: calendar, cacheDirectory: fixture.cache)
        #expect(try await restarted.load(now: now, codexHome: fixture.root) == retried)
        #expect(await restarted.parsedFileCount == 0)
    }

    @Test func appendedReadCostIsBoundedForLongSessions() async throws {
        let fixture = try fixture()
        let lines = (0..<2_000).map { token(-100, output: $0 + 1) }
        try write(lines, to: fixture.file, newline: true)
        let reader = reader(fixture)
        _ = try await reader.load(now: now, codexHome: fixture.root)
        let coldBytes = await reader.readByteCount
        try append(token(-10, output: 2_100) + "\n", to: fixture.file)
        let changed = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.incrementalFileCount == 1)
        #expect(await reader.readByteCount < 20_000)
        #expect(await reader.readByteCount < coldBytes / 10)
        #expect(changed == (try await reference(fixture: fixture, at: now)))
    }

    @Test func appendedAbortRetractsEOFOnlyTimingSamplesAcrossRestart() async throws {
        for restartBeforeAbort in [false, true] {
            let fixture = try fixture()
            try write([token(-100, output: 100), message(-60, role: "user"), token(-50, output: 300),
                       message(-50, role: "assistant", phase: "final_answer")], to: fixture.file, newline: true)
            let initialReader = reader(fixture)
            let first = try await initialReader.load(now: now, codexHome: fixture.root)
            #expect(first.replySpeedSamples.count == 1)
            #expect(first.topModels.first?.requests == 1)
            #expect(first.topModels.first?.averageTurnSeconds == 10)
            let continuation = restartBeforeAbort ? reader(fixture) : initialReader
            let cached = try await continuation.load(now: now, codexHome: fixture.root)
            #expect(cached == first)
            #expect(await continuation.parsedFileCount == 0)
            try append(event(-49, "task_aborted") + "\n", to: fixture.file)
            let aborted = try await continuation.load(now: now, codexHome: fixture.root)
            #expect(await continuation.incrementalFileCount == 1)
            #expect(aborted.replySpeedSamples.isEmpty)
            #expect(aborted.topModels.first?.requests == 0)
            #expect(aborted.topModels.first?.averageTurnSeconds == nil)
            #expect(aborted == (try await reference(fixture: fixture, at: now)))
        }
    }

    @Test func oversizedPartialLineKeepsDropStateAcrossAppend() async throws {
        let fixture = try fixture()
        try write([token(-100, output: 100)], to: fixture.file, newline: true)
        try append(String(repeating: "x", count: 17 * 1024 * 1024), to: fixture.file)
        let reader = reader(fixture)
        let first = try await reader.load(now: now, codexHome: fixture.root)
        #expect(first.readWarning?.contains("1 条记录无法解析") == true)
        try append("\n" + token(-10, output: 200) + "\n", to: fixture.file)
        let recovered = try await reader.load(now: now, codexHome: fixture.root)
        #expect(await reader.incrementalFileCount == 1)
        #expect(await reader.readByteCount < 2 * 1024 * 1024)
        #expect(recovered.allTime.output == 200)
        #expect(recovered == (try await reference(fixture: fixture, at: now)))
    }

    @Test func oversizedLineWithNewlineInTheSameChunkIsSkipped() async throws {
        let fixture = try fixture()
        let prefix = String(token(-20, output: 9_000).dropLast()) + #", "padding":""#
        let suffix = #""}"#
        let padding = String(repeating: "x", count: 16 * 1024 * 1024 + 1 - prefix.utf8.count - suffix.utf8.count)
        try write([token(-100, output: 100), prefix + padding + suffix, token(-10, output: 200)],
                  to: fixture.file, newline: true)

        let result = try await reader(fixture).load(now: now, codexHome: fixture.root)
        #expect(result.allTime.output == 200)
        #expect(result.readWarning?.contains("1 条记录无法解析") == true)
    }

    @Test func oversizedCompactionIsIgnoredAcrossRestartAndAppend() async throws {
        let fixture = try fixture()
        let timestamp = now.addingTimeInterval(-60).ISO8601Format()
        let compaction = """
        {"timestamp":"\(timestamp)","ordinal":12,"type":"compacted","payload":{"message":"
        """
        try write([token(-100, output: 100), compaction + String(repeating: "x", count: 17 * 1024 * 1024)],
                  to: fixture.file)
        let first = try await reader(fixture).load(now: now, codexHome: fixture.root)
        #expect(first.readWarning == nil)
        #expect(first.allTime.output == 100)

        try append("\"}}\n" + token(-10, output: 200) + "\n", to: fixture.file)
        let restarted = reader(fixture)
        let grown = try await restarted.load(now: now, codexHome: fixture.root)
        #expect(await restarted.incrementalFileCount == 1)
        #expect(await restarted.readByteCount < 20_000)
        #expect(grown.readWarning == nil)
        #expect(grown.allTime.output == 200)
        #expect(grown == (try await reference(fixture: fixture, at: now)))
    }

    @Test func reparsesLegacySummariesForCostBreakdown() async throws {
        let fixture = try fixture()
        let other = fixture.root.appendingPathComponent("other.jsonl")
        try write([token(-100, output: 100)], to: fixture.file, newline: true)
        try write([token(-50, output: 200)], to: other, newline: true)
        let first = try await reader(fixture).load(now: now, codexHome: fixture.root)
        let files = try #require(FileManager.default.enumerator(at: fixture.cache, includingPropertiesForKeys: nil))
        var seededLegacySummary = false
        for url in files.allObjects.compactMap({ $0 as? URL }) where url.pathExtension == "plist" {
            var plist = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
            guard var file = plist["file"] as? [String: Any] else { continue }
            let fingerprint = try #require(file["fingerprint"] as? [String: Any])
            let path = try #require(fingerprint["path"] as? String)
            guard URL(fileURLWithPath: path).lastPathComponent == fixture.file.lastPathComponent else { continue }
            file["parserVersion"] = 2
            var summary = try #require(file["summary"] as? [String: Any])
            summary["previousHasCostBreakdown"] = nil
            var buckets = try #require(summary["buckets"] as? [Any])
            for index in buckets.indices {
                guard var bucket = buckets[index] as? [String: Any], bucket["usage"] != nil else { continue }
                bucket["costBreakdown"] = nil
                buckets[index] = bucket
            }
            summary["buckets"] = buckets
            file["summary"] = summary
            seededLegacySummary = true
            plist["file"] = file
            try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
                .write(to: url, options: .atomic)
        }
        try #require(seededLegacySummary)

        let restarted = reader(fixture)
        let recovered = try await restarted.load(now: now, codexHome: fixture.root)
        #expect(await restarted.parsedFileCount == 1)
        #expect(await restarted.reusedFileCount == 1)
        #expect(recovered == first)
    }

    private struct Fixture { let root: URL; let file: URL; let cache: URL }
    private func fixture() throws -> Fixture {
        let base = TestFixtureDirectory.root.appendingPathComponent("codexmeter-incremental-" + UUID().uuidString)
        let root = base.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return Fixture(root: root, file: root.appendingPathComponent("session.jsonl"), cache: base.appendingPathComponent("cache"))
    }
    private func reader(_ fixture: Fixture) -> CodexUsageReader {
        CodexUsageReader(calendar: calendar, cacheDirectory: fixture.cache)
    }
    private func reference(fixture: Fixture, at date: Date) async throws -> UsageSnapshot {
        try await CodexUsageReader(calendar: calendar).load(now: date, codexHome: fixture.root)
    }
    private func write(_ lines: [String], to file: URL, newline: Bool = false) throws {
        try Data((lines.joined(separator: "\n") + (newline ? "\n" : "")).utf8).write(to: file, options: .atomic)
    }
    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
    private func line(_ offset: Double, type: String, payload: [String: Any]) -> String {
        let json: [String: Any] = ["timestamp": ISO8601DateFormatter().string(from: now.addingTimeInterval(offset)),
                                  "type": type, "payload": payload]
        return String(decoding: try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]), as: UTF8.self)
    }
    private func token(_ offset: Double, output: Int) -> String {
        line(offset, type: "event_msg", payload: ["type": "token_count", "info": ["total_token_usage":
            ["input_tokens": 100, "cached_input_tokens": 20, "output_tokens": output, "total_tokens": output + 100]]])
    }
    private func message(_ offset: Double, role: String, phase: String = "") -> String {
        line(offset, type: "response_item", payload: ["type": "message", "role": role,
            "phase": phase, "content": "PRIVATE_SYNTHETIC_MESSAGE"])
    }
    private func event(_ offset: Double, _ type: String) -> String {
        line(offset, type: "event_msg", payload: ["type": type])
    }
}
