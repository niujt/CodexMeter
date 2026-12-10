import Foundation
import Testing
@testable import CodexMeter

struct TaskMonitorTests {
    private func parse(_ events: [(String, String)]) throws -> MonitoredTask {
        let header = Data(#"{"payload":{"id":"session","cwd":"/work/example"}}"#.utf8)
        let lines = events.map { type, payload in
            """
            {"timestamp":"2026-12-10T10:00:00Z","type":"\(type)","payload":\(payload)}
            """
        }
        return try #require(TaskMonitorReader.parse(id: "rollout", header: header, tail: Data(lines.joined(separator: "\n").utf8)))
    }

    @Test func inputWaitOnlyEndsForMatchingCall() throws {
        let events = [
            ("event_msg", #"{"type":"task_started"}"#),
            ("response_item", #"{"type":"function_call","name":"request_user_input","call_id":"question"}"#),
            ("response_item", #"{"type":"function_call_output","call_id":"other"}"#)
        ]
        let waiting = try parse(events)
        #expect(waiting.project == "example")
        #expect(waiting.phase == .waiting)
        #expect(!waiting.stalled(at: waiting.lastActivity.addingTimeInterval(900)))

        let running = try parse(events + [("response_item", #"{"type":"function_call_output","call_id":"question"}"#)])
        #expect(running.phase == .running)
        #expect(running.stalled(at: running.lastActivity.addingTimeInterval(600)))
    }

    @Test func sameErrorWarnsWithinOneTurnAndResetsOnNewTurn() throws {
        let start = ("event_msg", #"{"type":"task_started","turn_id":"first"}"#)
        let error = ("event_msg", #"{"type":"error","codex_error_info":"server_overloaded"}"#)
        let end = ("event_msg", #"{"type":"task_complete","turn_id":"first"}"#)
        let failed = try parse([start, error, error, error, end])
        #expect(failed.phase == .failed)
        #expect(failed.repeatedError)

        let next = try parse([start, error, error, error, end,
                              ("event_msg", #"{"type":"task_started","turn_id":"next"}"#), end])
        #expect(next.phase == .running)
        #expect(!next.repeatedError)
    }
}
