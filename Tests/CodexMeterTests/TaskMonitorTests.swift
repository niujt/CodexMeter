import Foundation
import Testing
@testable import CodexMeter

struct TaskMonitorTests {
    private let header = #"{"type":"session_meta","payload":{"id":"session","cwd":"/work/example"}}"#
    private let started = #"{"type":"task_started","turn_id":"current"}"#
    private let error = #"{"type":"error","codex_error_info":{"server_overloaded":{}}}"#

    private func record(_ payload: String, type: String = "event_msg", second: Int = 0) -> String {
        #"{"timestamp":"2026-12-10T10:00:"# + String(format: "%02d", second) + #"Z","type":"\#(type)","payload":\#(payload)}"#
    }

    private func fixture() -> URL {
        TestFixtureDirectory.root.appendingPathComponent("task-monitor-" + UUID().uuidString)
    }

    private func rollout(in root: URL, day: String = "2024/02/29") throws -> URL {
        let folder = root.appendingPathComponent("sessions/" + day)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("rollout-synthetic.jsonl")
    }

    private func append(_ lines: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.utf8))
    }

    private func parse(_ events: [(String, String)]) async throws -> MonitoredTask {
        let root = fixture()
        defer { TestFixtureDirectory.cleanup(root) }
        let url = try rollout(in: root)
        let lines = [header] + events.map { record($0.1, type: $0.0) }
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        let tasks = try await TaskMonitorReader().read(source: CodexDataSource(root: root))
        return try #require(tasks.first)
    }

    @Test func matchesTitlesBySessionAndRefreshesRenamesWithoutReadingRolloutsAgain() async throws {
        let root = fixture()
        defer { TestFixtureDirectory.cleanup(root) }
        let first = try rollout(in: root)
        let second = first.deletingLastPathComponent().appendingPathComponent("rollout-other.jsonl")
        let contents = header + "\n" + record(started)
        try Data(contents.utf8).write(to: first)
        try Data(contents.replacingOccurrences(of: #""session""#, with: #""OTHER""#).utf8).write(to: second)
        let reader = TaskMonitorReader()
        let source = CodexDataSource(root: root)
        let index = root.appendingPathComponent("session_index.jsonl")
        let untitled = try await reader.read(source: source, includeTitles: true)
        #expect(untitled.count == 2)
        #expect(untitled.allSatisfy { $0.conversationTitle == nil })
        let titles = """
        {"id":"SESSION","thread_name":"检查布局"}
        {"id":"other","thread_name":"测试搜索"}
        """
        try Data(titles.utf8).write(to: index)
        let tasks = try await reader.read(source: source, includeTitles: true)
        #expect(tasks.first { $0.id == "session" }?.conversationTitle == "检查布局")
        #expect(tasks.first { $0.id == "OTHER" }?.conversationTitle == "测试搜索")
        try append("\n" + #"{"id":"other","thread_name":"更新搜索"}"#, to: index)
        let renamed = try await reader.read(source: source, includeTitles: true)
        #expect(renamed.first { $0.id == "OTHER" }?.conversationTitle == "更新搜索")
        #expect(await reader.lastReadMetrics.logsOpened == 0)
        let compact = try await reader.read(source: source)
        #expect(compact.allSatisfy { $0.conversationTitle == nil })
        let restricted = CodexDataSource(root: root.appendingPathComponent("sessions"))
        let limited = try await reader.read(source: restricted, includeTitles: true)
        #expect(limited.count == 2)
        #expect(limited.allSatisfy { $0.conversationTitle == nil })
    }

    @Test func findsResumedChatInOldFolderWithLargeToolOutput() async throws {
        let root = fixture()
        defer { TestFixtureDirectory.cleanup(root) }
        let url = try rollout(in: root)
        let output = #"{"output":""# + String(repeating: "x", count: 4 * 1024 * 1024)
            + #"","call_id":"tool","type":"custom_tool_call_output"}"#
        let lines = [
            header, record(started, second: 17),
            record(output, type: "response_item", second: 18),
            record(#"{"type":"token_count"}"#, second: 19)
        ]
        let data = Data(lines.joined(separator: "\n").utf8)
        try data.write(to: url)
        let reader = TaskMonitorReader()
        let tasks = try await reader.read(source: CodexDataSource(root: root))
        #expect(tasks.count == 1)
        #expect(tasks.first?.id == "session")
        #expect(tasks.first?.phase == .running)
        #expect(tasks.first?.lastActivity == ISO8601DateFormatter().date(from: "2026-12-10T10:00:19Z"))
        let metrics = await reader.lastReadMetrics
        #expect(metrics.bytesRead < data.count * 2 + 64 * 1024)
    }

    @Test func pollsThousandsOfHistoricalRolloutsWithoutWalkingTheTreeAgain() async throws {
        let root = fixture()
        defer { TestFixtureDirectory.cleanup(root) }
        let now = Date()
        let old = now.addingTimeInterval(-3 * 86_400)
        let manager = FileManager.default
        let archived = root.appendingPathComponent("sessions/archived_sessions")
        try manager.createDirectory(at: archived, withIntermediateDirectories: true)
        try Data((header + "\n" + record(started)).utf8).write(to: archived.appendingPathComponent("rollout-archived.jsonl"))
        let active = try rollout(in: root, day: "2026/12/10")
        try Data((header + "\n" + record(started) + "\n").utf8).write(to: active)
        var resumed = active
        for day in 0..<128 {
            let path = String(format: "2024/%02d/%02d", day / 28 + 1, day % 28 + 1)
            let folder = try rollout(in: root, day: path).deletingLastPathComponent()
            for index in 0..<16 {
                let url = folder.appendingPathComponent("rollout-\(index).jsonl")
                try Data((#"{"payload":{"id":"old-\#(day)-\#(index)"}}"# + "\n").utf8).write(to: url)
                try manager.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
                resumed = url
            }
        }
        // Let the filesystem finish delivering events from fixture setup before measuring steady reads.
        try await Task.sleep(for: .milliseconds(350))
        let source = CodexDataSource(root: root)
        let reader = TaskMonitorReader()
        #expect(try await reader.read(source: source, now: now).map(\.id) == ["session"])
        let cold = await reader.lastReadMetrics
        #expect(cold.directoriesListed >= 128)
        #expect(cold.rolloutsInspected == 2_049)
        #expect(cold.logsOpened == 1)

        for _ in 0..<5 {
            #expect(try await reader.read(source: source, now: now).map(\.id) == ["session"])
            let warm = await reader.lastReadMetrics
            #expect(warm.directoriesListed == 0)
            #expect(warm.rolloutsInspected == 1)
            #expect(warm.bytesRead == 0)
        }

        // Appending in place does not update the creation-day directory's modification time.
        let folder = resumed.deletingLastPathComponent()
        let modified = try manager.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date
        try append(record(started, second: 30) + "\n", to: resumed)
        #expect(try manager.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date == modified)
        var tasks = try await reader.read(source: source, now: now)
        for _ in 0..<20 where tasks.count == 1 {
            try await Task.sleep(for: .milliseconds(50))
            tasks = try await reader.read(source: source, now: now)
        }
        #expect(Set(tasks.map(\.id)) == ["session", "old-127-15"])
        #expect(tasks.first { $0.id == "old-127-15" }?.phase == .running)
        let resumedRead = await reader.lastReadMetrics
        #expect(resumedRead.directoriesListed == 0)
        #expect(resumedRead.rolloutsInspected == 2)
        #expect(resumedRead.logsOpened == 1)
        #expect(try await reader.read(source: source, now: now.addingTimeInterval(3 * 86_400)).isEmpty)
    }

    @Test func discoversMovedDirectoryAndIgnoresSymbolicLinks() async throws {
        let root = fixture()
        defer { TestFixtureDirectory.cleanup(root) }
        let manager = FileManager.default
        let sessions = root.appendingPathComponent("sessions")
        let incoming = root.appendingPathComponent("incoming")
        let outside = root.appendingPathComponent("outside")
        for folder in [sessions, incoming, outside] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let records = header + "\n" + record(started) + "\n" + record(#"{"type":"task_complete","turn_id":"current"}"#) + "\n"
        for folder in [incoming, outside] {
            try Data(records.utf8).write(to: folder.appendingPathComponent("rollout-synthetic.jsonl"))
        }
        let reader = TaskMonitorReader()
        let source = CodexDataSource(root: root)
        #expect(try await reader.read(source: source).isEmpty)

        let newFolder = sessions.appendingPathComponent("moved")
        try manager.createSymbolicLink(at: sessions.appendingPathComponent("linked"), withDestinationURL: outside)
        try manager.moveItem(at: incoming, to: newFolder)
        var tasks = try await reader.read(source: source)
        for _ in 0..<20 where tasks.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            tasks = try await reader.read(source: source)
        }
        #expect(tasks.count == 1)
        #expect(tasks.first?.phase == .completed)
        try manager.moveItem(at: newFolder, to: incoming)
        #expect(try await reader.read(source: source).isEmpty)
    }

    @Test func streamsLongTurnsAndOnlyReadsNewBytesOnAppend() async throws {
        let root = fixture()
        defer { TestFixtureDirectory.cleanup(root) }
        let url = try rollout(in: root)
        let output = record(#"{"type":"custom_tool_call_output","output":""#
            + String(repeating: "x", count: 16 * 1024) + #""}"#, type: "response_item")
        var lines = [header, record(started), record(error), record(error)]
        lines += Array(repeating: output, count: 768)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        let source = CodexDataSource(root: root)
        let reader = TaskMonitorReader()
        #expect(try await reader.read(source: source).first?.phase == .running)
        let cold = await reader.lastReadMetrics
        #expect(cold.largestRead <= 512 * 1024)

        let wait = record(#"{"type":"function_call","name":"request_user_input","call_id":"question"}"#, type: "response_item")
        let partial = wait.index(wait.endIndex, offsetBy: -2)
        try append(String(wait[..<partial]), to: url)
        #expect(try await reader.read(source: source).first?.phase == .running)
        try append(String(wait[partial...]), to: url)
        #expect(try await reader.read(source: source).first?.phase == .waiting)
        // Also show valid records before the writer has added a trailing newline.
        try append("\n" + record(#"{"type":"custom_tool_call_output","call_id":"other"}"#, type: "response_item") + "\n", to: url)
        #expect(try await reader.read(source: source).first?.phase == .waiting)
        try append(record(#"{"type":"function_call_output","call_id":"question"}"#, type: "response_item") + "\n"
            + record(error) + "\n" + record(#"{"type":"task_complete","turn_id":"current"}"#) + "\n", to: url)
        let task = try await reader.read(source: source).first
        #expect(task?.phase == .failed)
        #expect(task?.repeatedError == true)
        let appended = await reader.lastReadMetrics
        #expect(appended.logsOpened == 1)
        #expect(appended.bytesRead < 4 * 1024)

        try Data((header + "\n" + record(#"{"type":"turn_aborted"}"#)).utf8).write(to: url, options: .atomic)
        #expect(try await reader.read(source: source).first?.phase == .stopped)
    }

    @Test func inputWaitOnlyEndsForMatchingCall() async throws {
        let events = [
            ("event_msg", started),
            ("response_item", #"{"type":"function_call","name":"request_user_input","call_id":"question"}"#),
            ("response_item", #"{"type":"function_call_output","call_id":"other"}"#)
        ]
        let waiting = try await parse(events)
        #expect(waiting.project == "example")
        #expect(waiting.phase == .waiting)
        #expect(!waiting.stalled(at: waiting.lastActivity.addingTimeInterval(900)))

        let running = try await parse(events + [("response_item", #"{"type":"function_call_output","call_id":"question"}"#)])
        #expect(running.phase == .running)
        #expect(running.stalled(at: running.lastActivity.addingTimeInterval(600)))
    }

    @Test func sameErrorWarnsWithinOneTurnAndResetsOnNewTurn() async throws {
        let start = ("event_msg", started)
        let error = ("event_msg", error)
        let end = ("event_msg", #"{"type":"task_complete","turn_id":"current"}"#)
        let failed = try await parse([start, error, error, error, end])
        #expect(failed.phase == .failed)
        #expect(failed.repeatedError)

        let next = try await parse([start, error, error, error, end,
                                    ("event_msg", #"{"type":"task_started","turn_id":"next"}"#), end])
        #expect(next.phase == .running)
        #expect(!next.repeatedError)
    }
}
