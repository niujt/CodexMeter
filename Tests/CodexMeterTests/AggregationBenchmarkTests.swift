import Foundation
import Testing
@testable import CodexMeter

struct AggregationBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODEX_HEALTH_BENCHMARK"] == "1"))
    func sevenDaysOfHourlyUsageWithRepeatedSingleFileAppends() async throws {
        let base = TestFixtureDirectory.root.appendingPathComponent("codexmeter-aggregation-" + UUID().uuidString)
        let sessions = base.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_797_119_999) // 23:59:59 UTC
        let files = 100
        let hours = 7 * 24
        let rounds = 9
        let first = now.addingTimeInterval(1 - Double(hours * 3_600))
        let reset = Int(now.timeIntervalSince1970) + 1
        let formatter = ISO8601DateFormatter()
        func sample(at date: Date, sequence: Int) -> String {
            let timestamp = formatter.string(from: date)
            let model = sequence % 2
            let count = sequence + 1
            return """
            {"timestamp":"\(timestamp)","type":"turn_context","payload":{"model":"synthetic-\(model)"}}
            {"timestamp":"\(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(count * 80),"output_tokens":\(count * 20),"total_tokens":\(count * 100)}},"rate_limits":{"limit_id":"codex","secondary":{"used_percent":\(count / 2),"window_minutes":10080,"resets_at":\(reset)}}}}

            """
        }
        for index in 0..<files {
            var rows = "{\"type\":\"session_meta\",\"payload\":{\"id\":\"test-\(index)\",\"cwd\":\"/synthetic/project-\(index)\"}}\n"
            for hour in 0..<hours {
                rows += sample(at: first.addingTimeInterval(Double(hour * 3_600 + index)), sequence: hour)
            }
            try Data(rows.utf8).write(to: sessions.appendingPathComponent("\(index).jsonl"))
        }

        let reader = CodexUsageReader(calendar: calendar, cacheDirectory: base.appendingPathComponent("cache"))
        var start = ContinuousClock.now
        let cold = try await reader.load(now: now, codexHome: sessions)
        let coldMS = milliseconds(start.duration(to: .now))
        let coldBuckets = await reader.aggregatedBucketCount
        #expect(cold.fileCount == files)
        #expect(cold.topModels.count == 2)
        #expect(cold.lastSevenDays.total == files * hours * 100)
        #expect(cold.rateTimeline.first?.tokens == cold.lastSevenDays.total)

        let active = sessions.appendingPathComponent("0.jsonl")
        var incremental = cold
        var appendMS: [Double] = []
        var appendBuckets: [Int] = []
        var reused: [Int] = []
        for round in 0..<rounds {
            let handle = try FileHandle(forWritingTo: active)
            try handle.seekToEnd()
            let row = sample(at: now.addingTimeInterval(Double(round - rounds)), sequence: hours + round)
            try handle.write(contentsOf: Data(row.utf8))
            try handle.close()
            start = .now
            incremental = try await reader.load(now: now, codexHome: sessions)
            appendMS.append(milliseconds(start.duration(to: .now)))
            appendBuckets.append(await reader.aggregatedBucketCount)
            reused.append(await reader.reusedAggregateCount)
            #expect(await reader.incrementalFileCount == 1)
            #expect(await reader.parsedFileCount == 1)
            #expect(appendBuckets.last == hours + 1)
            #expect(reused.last == files - 1)
            let expected = (files * hours + round + 1) * 100
            #expect(incremental.lastSevenDays.total == expected)
            #expect(incremental.rateTimeline.first?.tokens == expected)
        }
        start = .now
        let full = try await reader.load(now: now, codexHome: sessions, force: true)
        let fullMS = milliseconds(start.duration(to: .now))
        let fullBuckets = await reader.aggregatedBucketCount
        let matches = incremental == full
        #expect(matches)
        let median = appendMS.sorted()[rounds / 2]
        let result: [String: Any] = [
            "synthetic": true, "files": files, "hours_per_file": hours, "append_rounds": rounds,
            "cold_ms": coldMS, "append_ms": appendMS, "append_median_ms": median, "forced_full_ms": fullMS,
            "cold_aggregated_buckets": coldBuckets, "append_aggregated_buckets": appendBuckets,
            "append_reused_contributions": reused, "full_aggregated_buckets": fullBuckets,
            "append_matches_full_parse": matches
        ]
        let report = base.appendingPathComponent("aggregation-benchmark.json")
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: report)
        print("Aggregation benchmark \(report.path)")
        print("cold_ms=\(coldMS) append_median_ms=\(median) forced_full_ms=\(fullMS) matches=\(matches)")
        print("append_aggregated_buckets=\(appendBuckets) append_reused_contributions=\(reused)")
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }
}
