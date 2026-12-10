import Foundation

struct MonitoredTask: Identifiable, Sendable {
    enum Phase: String, Sendable {
        case running = "执行中"
        case tool = "调用工具"
        case waiting = "等待输入"
        case completed = "已完成"
        case stopped = "已中止"
        case failed = "失败"

        var active: Bool { self == .running || self == .tool || self == .waiting }
    }

    let id: String
    let project: String
    var phase: Phase
    var lastActivity: Date
    var repeatedError = false

    func stalled(at now: Date) -> Bool {
        (phase == .running || phase == .tool) && now.timeIntervalSince(lastActivity) >= 600
    }

    func priority(at now: Date) -> Int {
        if repeatedError || stalled(at: now) || phase == .failed { return 0 }
        if phase == .waiting { return 1 }
        return phase.active ? 2 : 3
    }
}

actor TaskMonitorReader {
    static let shared = TaskMonitorReader()
    private var cache: [URL: CachedTask] = [:]

    private struct CachedTask {
        let modified: Date
        let size: Int
        let task: MonitoredTask?
    }

    func read(source: CodexDataSource, now: Date = .now) throws -> [MonitoredTask] {
        let root = source.home?.appendingPathComponent("sessions", isDirectory: true) ?? source.root
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let rootValues = try root.resourceValues(forKeys: keys)
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else { return [] }

        // Rollouts stay in their creation-day folder when an old chat resumes.
        // Inspect file metadata throughout the sessions tree, then open only recent rollouts.
        var nextCache: [URL: CachedTask] = [:]
        var folders = [root]
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink == false else { continue }
                if values.isDirectory == true {
                    if !["archived_sessions", ".git"].contains(url.lastPathComponent) { folders.append(url) }
                    continue
                }
                guard values.isRegularFile == true, url.pathExtension == "jsonl",
                      url.lastPathComponent.hasPrefix("rollout-"), let modified = values.contentModificationDate, let size = values.fileSize,
                      now.timeIntervalSince(modified) <= 172_800 else { continue }
                if let cached = cache[url], cached.modified == modified, cached.size == size {
                    nextCache[url] = cached
                } else if let handle = try? FileHandle(forReadingFrom: url) {
                    defer { try? handle.close() }
                    let header = try handle.read(upToCount: 64 * 1024) ?? Data()
                    var window = min(size, 512 * 1024)
                    var task: MonitoredTask?
                    while window > 0 {
                        try Task.checkCancellation()
                        let offset = size - window
                        try handle.seek(toOffset: UInt64(offset))
                        let tail = try handle.read(upToCount: window) ?? Data()
                        task = Self.parse(id: url.lastPathComponent, header: header, tail: tail, truncated: offset > 0)
                        if task != nil || offset == 0 { break }
                        window += min(window, offset)
                    }
                    nextCache[url] = CachedTask(modified: modified, size: size, task: task)
                }
            }
        }
        cache = nextCache
        return cache.values.compactMap(\.task).sorted {
            let lhs = $0.priority(at: now)
            let rhs = $1.priority(at: now)
            if lhs != rhs { return lhs < rhs }
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return $0.id < $1.id
        }
    }

    static func parse(id: String, header: Data, tail: Data, truncated: Bool = false) -> MonitoredTask? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        let wholeSeconds = ISO8601DateFormatter()
        func object(_ line: Data) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        }
        let metadata = header.split(separator: 10, maxSplits: 1).first.flatMap(object)?["payload"] as? [String: Any]
        let project = (metadata?["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "未知项目"
        var task: MonitoredTask?
        var errorCounts: [String: Int] = [:]
        var inputCall: String?
        var fatalError = false
        var turnID: String?
        let lines = tail.split(separator: 10, omittingEmptySubsequences: false)
        for line in lines.dropFirst(truncated ? 1 : 0).dropLast(tail.last == 10 ? 1 : 0) {
            guard let record = object(line), let raw = record["timestamp"] as? String,
                  let date = formatter.date(from: raw) ?? wholeSeconds.date(from: raw),
                  let payload = record["payload"] as? [String: Any] else { continue }
            let event = (record["type"] as? String ?? "", payload["type"] as? String ?? "")
            switch event {
            case ("event_msg", "task_started"):
                task = MonitoredTask(id: metadata?["id"] as? String ?? id, project: project, phase: .running, lastActivity: date)
                turnID = payload["turn_id"] as? String
                fatalError = false
                errorCounts.removeAll()
                inputCall = nil
            case ("event_msg", "task_complete"), ("event_msg", "task_aborted"), ("event_msg", "turn_aborted"):
                if let turnID, let ending = payload["turn_id"] as? String, ending != turnID { continue }
                let phase: MonitoredTask.Phase = fatalError ? .failed : (event.1 == "task_complete" ? .completed : .stopped)
                if task == nil {
                    guard !truncated else { continue }
                    task = MonitoredTask(id: metadata?["id"] as? String ?? id, project: project, phase: phase, lastActivity: date)
                }
                task?.phase = phase
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                guard task?.phase.active == true else { continue }
                if (payload["name"] as? String) == "request_user_input", let callID = payload["call_id"] as? String {
                    inputCall = callID
                    task?.phase = .waiting
                } else if inputCall == nil {
                    task?.phase = .tool
                }
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
                guard task?.phase.active == true else { continue }
                if inputCall == payload["call_id"] as? String { inputCall = nil }
                if inputCall == nil { task?.phase = .running }
            case ("event_msg", "error"), ("event_msg", "stream_error"):
                guard task?.phase.active == true else { continue }
                let info = payload["codex_error_info"]
                let kind = info as? String ?? (info as? [String: Any])?.keys.sorted().first
                if let signature = kind ?? (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !signature.isEmpty {
                    let key = String(signature.prefix(256))
                    errorCounts[key, default: 0] += 1
                    if errorCounts[key, default: 0] >= 3 { task?.repeatedError = true }
                }
                if event.1 == "error" { fatalError = true }
            case ("event_msg", "agent_message"), ("event_msg", "agent_reasoning"),
                 ("event_msg", "token_count"), ("event_msg", "exec_command_begin"), ("event_msg", "exec_command_end"):
                guard task?.phase.active == true else { continue }
            default:
                continue
            }
            if let previous = task?.lastActivity { task?.lastActivity = max(date, previous) }
        }
        return task
    }
}
