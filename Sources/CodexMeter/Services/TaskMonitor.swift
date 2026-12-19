import CoreServices
import Darwin
import Foundation
import Synchronization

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
    var conversationTitle: String?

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

    struct ReadMetrics {
        fileprivate(set) var directoriesListed = 0
        fileprivate(set) var rolloutsInspected = 0
        fileprivate(set) var logsOpened = 0
        fileprivate(set) var bytesRead = 0
        fileprivate(set) var largestRead = 0
    }

    private struct FileInfo: Equatable {
        struct Identity: Equatable {
            let device: dev_t
            let inode: ino_t
        }

        let identity: Identity
        let size: Int
        let modified: Date
        let changed: Date
        let kind: mode_t
        let hidden: Bool

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            identity = Identity(device: info.st_dev, inode: info.st_ino)
            size = Int(info.st_size)
            modified = Self.date(info.st_mtimespec)
            changed = Self.date(info.st_ctimespec)
            kind = info.st_mode & S_IFMT
            hidden = info.st_flags & UInt32(UF_HIDDEN) != 0
        }

        private static func date(_ time: timespec) -> Date {
            Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
        }
    }

    private struct CachedTask {
        let file: FileInfo
        let state: RolloutState
        let task: MonitoredTask?
        let offset: Int
        let head: Data
        let checkpoint: Data
    }

    private struct TitleIndexKey: Equatable {
        let home: URL
        let file: FileInfo
        let ids: Set<String>
    }

    private var titleCache: (key: TitleIndexKey, titles: [String: String])?
    private var cache: [String: CachedTask] = [:]
    private var root: String?
    private var rootIdentity: FileInfo.Identity?
    private var watcher: SessionChanges?
    private var lastFullScan: ContinuousClock.Instant?
    private var lastReadAt: Date?
    private(set) var lastReadMetrics = ReadMetrics()

    func read(source: CodexDataSource, now: Date = .now, includeTitles: Bool = false) async throws -> [MonitoredTask] {
        lastReadMetrics = ReadMetrics()
        let url = source.home?.appendingPathComponent("sessions", isDirectory: true) ?? source.root
        try Task.checkCancellation()
        guard let directory = FileInfo(url.path) else {
            // Surface the filesystem error through the existing refresh UI.
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return []
        }
        guard directory.kind == S_IFDIR else { return [] }
        // FSEvents and directory enumeration use physical paths (e.g. /private/var).
        guard let resolved = realpath(url.path, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(resolved) }
        let path = String(cString: resolved)
        if root != path || rootIdentity != directory.identity {
            cache.removeAll()
            titleCache = nil
            root = path
            rootIdentity = directory.identity
            watcher = SessionChanges(path: path)
            lastFullScan = nil
            lastReadAt = nil
        }

        let changes = watcher?.drain()
        let previousFullScan = lastFullScan
        // If a scan fails or is cancelled after draining notifications, reconcile on retry.
        lastFullScan = nil
        if let changes, !changes.rescan, let previousFullScan,
           previousFullScan.duration(to: .now) < .seconds(300),
           lastReadAt.map({ $0 <= now }) == true {
            var rollouts = Set(cache.keys)
            for changedPath in changes.paths {
                try Task.checkCancellation()
                guard let components = Self.relativeComponents(changedPath, under: path) else { continue }
                if components.isEmpty || FileInfo(changedPath)?.kind == S_IFDIR {
                    guard Self.isDirectoryPath(components, under: path) else { continue }
                    _ = try scan(changedPath, now: now)
                } else if let name = components.last, Self.isRollout(name) {
                    rollouts.insert(changedPath)
                }
            }
            for rollout in rollouts {
                try Task.checkCancellation()
                // A changed directory may have moved or been replaced by a symlink.
                guard let components = Self.relativeComponents(rollout, under: path),
                      Self.isDirectoryPath(components.dropLast(), under: path) else {
                    cache.removeValue(forKey: rollout)
                    continue
                }
                try refresh(rollout, file: FileInfo(rollout), now: now)
            }
            lastFullScan = previousFullScan
        } else {
            let found = try scan(path, now: now)
            cache = cache.filter { found.contains($0.key) }
            lastFullScan = .now
        }
        lastReadAt = now
        var tasks = cache.values.compactMap(\.task).sorted {
            let lhs = $0.priority(at: now)
            let rhs = $1.priority(at: now)
            if lhs != rhs { return lhs < rhs }
            if $0.lastActivity != $1.lastActivity { return $0.lastActivity > $1.lastActivity }
            return $0.id < $1.id
        }
        guard includeTitles, !tasks.isEmpty, let home = source.home,
              let file = FileInfo(home.appendingPathComponent("session_index.jsonl").path),
              file.kind == S_IFREG else { return tasks }

        // A conversation can be renamed without touching its rollout.
        let key = TitleIndexKey(home: home, file: file, ids: Set(tasks.map { $0.id.lowercased() }))
        if titleCache?.key != key {
            let titles = await CodexUsageReader.sessionTitles(for: key.ids, codexHome: home)
            try Task.checkCancellation()
            titleCache = (key, titles)
        }
        for index in tasks.indices {
            tasks[index].conversationTitle = titleCache?.titles[tasks[index].id.lowercased()]
        }
        return tasks
    }

    private func scan(_ path: String, now: Date) throws -> Set<String> {
        var found: Set<String> = []
        var folders = [path]
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            guard FileInfo(folder)?.kind == S_IFDIR else { continue }
            lastReadMetrics.directoriesListed += 1
            let prefix = folder == "/" ? folder : folder + "/"
            for name in try FileManager.default.contentsOfDirectory(atPath: folder) {
                try Task.checkCancellation()
                guard !name.hasPrefix("."), name != "archived_sessions" else { continue }
                let child = prefix + name
                guard let file = FileInfo(child), !file.hidden else { continue }
                if file.kind == S_IFDIR {
                    folders.append(child)
                } else if Self.isRollout(name) {
                    try refresh(child, file: file, now: now)
                    if cache[child] != nil { found.insert(child) }
                }
            }
        }
        return found
    }

    private static func relativeComponents(_ path: String, under root: String) -> [Substring]? {
        if path == root { return [] }
        let prefix = root == "/" ? root : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let components = path.dropFirst(prefix.count).split(separator: "/")
        guard components.allSatisfy({ !$0.hasPrefix(".") && $0 != "archived_sessions" }) else { return nil }
        return components
    }

    private static func isDirectoryPath(_ components: some Sequence<Substring>, under root: String) -> Bool {
        var path = root == "/" ? "" : root
        for component in components {
            path += "/" + component
            guard let folder = FileInfo(path), folder.kind == S_IFDIR, !folder.hidden else { return false }
        }
        return true
    }

    private static func isRollout(_ name: some StringProtocol) -> Bool {
        name.hasPrefix("rollout-") && name.hasSuffix(".jsonl")
    }

    private func refresh(_ path: String, file: FileInfo?, now: Date) throws {
        lastReadMetrics.rolloutsInspected += 1
        guard let file, file.kind == S_IFREG, !file.hidden, now.timeIntervalSince(file.modified) <= 172_800 else {
            cache.removeValue(forKey: path)
            return
        }
        let previously = cache[path]
        guard previously?.file != file else { return }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            cache.removeValue(forKey: path)
            return
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == file.identity.device, opened.st_ino == file.identity.inode,
              opened.st_size >= file.size else {
            cache.removeValue(forKey: path)
            return
        }
        lastReadMetrics.logsOpened += 1
        let log = RolloutLog(handle: handle, size: file.size)
        defer {
            lastReadMetrics.bytesRead += log.bytesRead
            lastReadMetrics.largestRead = max(lastReadMetrics.largestRead, log.largestRead)
        }

        let head: Data
        let result: RolloutLog.Result
        if let previously, previously.file.identity == file.identity, previously.offset > 0,
           previously.file.size < file.size,
           try log.read(at: 0, count: previously.head.count) == previously.head,
           try log.read(at: previously.offset - previously.checkpoint.count,
                        count: previously.checkpoint.count) == previously.checkpoint {
            head = previously.head
            result = try log.forward(from: previously.offset, state: previously.state)
        } else {
            let header = try log.read(at: 0, count: min(file.size, 64 * 1024))
            head = Data(Array(header.prefix(256)))
            let state = RolloutState(filename: URL(fileURLWithPath: path).lastPathComponent, header: header)
            result = try log.latestTurn(state: state)
        }
        let marker = min(256, result.offset)
        let checkpoint = try log.read(at: result.offset - marker, count: marker)
        cache[path] = CachedTask(file: file, state: result.state, task: result.task, offset: result.offset,
                                 head: head, checkpoint: checkpoint)
    }
}

private final class SessionChanges {
    struct Batch {
        var paths: Set<String> = []
        var rescan = false
    }

    private final class Pending {
        let batch = Mutex(Batch())
    }

    private let pending = Pending()
    private let stream: FSEventStreamRef

    init?(path: String) {
        let pending = self.pending
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(pending).toOpaque(),
                                           retain: { info in
                                               if let info { _ = Unmanaged<Pending>.fromOpaque(info).retain() }
                                               return info
                                           }, release: { if let info = $0 { Unmanaged<Pending>.fromOpaque(info).release() } }, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
                                            kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let pending = Unmanaged<Pending>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
            let rescanFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs |
                kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagEventIdsWrapped |
                kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
            let isDirectory = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
            let newDirectory = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)
            pending.batch.withLock { batch in
                for index in 0..<count where !batch.rescan {
                    if flags[index] & rescanFlags != 0 || batch.paths.count >= 1_024 {
                        batch = Batch(rescan: true)
                    } else if let path = paths[index] as? String, let name = path.split(separator: "/").last,
                              (flags[index] & isDirectory != 0 && flags[index] & newDirectory != 0)
                                  || (name.hasPrefix("rollout-") && name.hasSuffix(".jsonl")) {
                        batch.paths.insert(path)
                    }
                }
            }
        }, &context, [path] as CFArray, UInt64(kFSEventStreamEventIdSinceNow), 0.25, flags) else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "CodexMeter.TaskMonitor.FSEvents"))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    func drain() -> Batch {
        FSEventStreamFlushSync(stream)
        return pending.batch.withLock { batch in
            defer { batch = Batch() }
            return batch
        }
    }
}

private final class RolloutLog {
    struct Result {
        let state: RolloutState
        let task: MonitoredTask?
        let offset: Int

        init(state: RolloutState, offset: Int, pending: RolloutEvent?) {
            self.state = state
            self.offset = offset
            var display = state
            if let pending { display.apply(pending) }
            task = display.task
        }
    }

    private static let blockSize = 512 * 1024
    private static let newline = Data([10])
    private let handle: FileHandle
    private let size: Int
    private let decoder = JSONDecoder()
    private(set) var bytesRead = 0
    private(set) var largestRead = 0

    init(handle: FileHandle, size: Int) {
        self.handle = handle
        self.size = size
    }

    func read(at offset: Int, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        try Task.checkCancellation()
        try handle.seek(toOffset: UInt64(offset))
        let bytes = try handle.read(upToCount: count) ?? Data()
        bytesRead += bytes.count
        largestRead = max(largestRead, bytes.count)
        guard bytes.count == count else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }

    // Read disjoint blocks backwards until the latest complete task_started. Only
    // projected state events are kept. Use a streaming forward pass for unusually
    // event-heavy turns so the reverse buffer stays bounded.
    func latestTurn(state: RolloutState) throws -> Result {
        var events: [RolloutEvent] = []
        var pending: RolloutEvent?
        var completeEnd: Int?
        var lineEnd = size
        var blockEnd = size
        var foundStart = false
        var firstBlock = Data()
        while blockEnd > 0, !foundStart {
            let blockStart = max(0, blockEnd - Self.blockSize)
            let block = try read(at: blockStart, count: blockEnd - blockStart)
            if blockStart == 0 { firstBlock = block }
            var end = block.count
            while let index = block.range(of: Self.newline, options: .backwards, in: 0..<end)?.lowerBound {
                let lineStart = blockStart + index + 1
                if completeEnd == nil { completeEnd = lineStart }
                if let event = try event(in: lineStart..<lineEnd, block: block, at: blockStart) {
                    if lineEnd == size {
                        pending = event
                    } else {
                        events.append(event)
                        if case .started = event.kind {
                            foundStart = true
                            break
                        }
                        if events.count == 4_096 { return try forward(from: 0, state: state) }
                    }
                }
                lineEnd = lineStart - 1
                end = index
            }
            blockEnd = blockStart
        }
        if !foundStart, let first = try event(in: 0..<lineEnd, block: firstBlock, at: 0) {
            if lineEnd == size {
                pending = first
            } else {
                events.append(first)
            }
        }
        var replay = state
        for event in events.reversed() { replay.apply(event) }
        return Result(state: replay, offset: completeEnd ?? 0, pending: pending)
    }

    func forward(from offset: Int, state: RolloutState) throws -> Result {
        var state = state
        var lineStart = offset
        var blockStart = offset
        var block = Data()
        while blockStart < size {
            block = try read(at: blockStart, count: min(Self.blockSize, size - blockStart))
            var start = 0
            while let index = block.range(of: Self.newline, in: start..<block.count)?.lowerBound {
                let end = blockStart + index
                if let event = try event(in: lineStart..<end, block: block, at: blockStart) { state.apply(event) }
                lineStart = end + 1
                start = index + 1
            }
            blockStart += block.count
        }
        let pending = try event(in: lineStart..<size, block: block, at: blockStart - block.count)
        return Result(state: state, offset: lineStart, pending: pending)
    }

    private func event(in range: Range<Int>, block: Data, at blockStart: Int) throws -> RolloutEvent? {
        guard !range.isEmpty else { return nil }
        try Task.checkCancellation()
        let line: Data
        if range.lowerBound >= blockStart, range.upperBound <= blockStart + block.count {
            line = block[(range.lowerBound - blockStart)..<(range.upperBound - blockStart)]
        } else {
            // Decode a record crossing a block boundary once, without accumulating the suffix.
            line = try read(at: range.lowerBound, count: range.count)
        }
        return autoreleasepool { try? decoder.decode(RolloutEvent.self, from: line) }
    }
}

private struct RolloutEvent: Decodable {
    enum Kind {
        case started(turnID: String?)
        case ended(turnID: String?, phase: MonitoredTask.Phase)
        case tool(inputCall: String?)
        case output(callID: String?)
        case error(signature: String?, fatal: Bool)
        case activity
    }

    let date: Date
    let kind: Kind

    private enum Key: String, CodingKey {
        case timestamp, type, payload, name, message
        case turnID = "turn_id"
        case callID = "call_id"
        case errorInfo = "codex_error_info"
    }

    private struct IgnoredValue: Decodable {
        init(from decoder: any Decoder) throws {}
    }

    init(from decoder: any Decoder) throws {
        let record = try decoder.container(keyedBy: Key.self)
        let payload = try record.nestedContainer(keyedBy: Key.self, forKey: .payload)
        let type = try payload.decode(String.self, forKey: .type)
        switch (try record.decode(String.self, forKey: .type), type) {
        case ("event_msg", "task_started"):
            kind = .started(turnID: try? payload.decode(String.self, forKey: .turnID))
        case ("event_msg", "task_complete"), ("event_msg", "task_aborted"), ("event_msg", "turn_aborted"):
            let completed = type == "task_complete"
            kind = .ended(turnID: try? payload.decode(String.self, forKey: .turnID), phase: completed ? .completed : .stopped)
        case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
            let name = try? payload.decode(String.self, forKey: .name)
            kind = .tool(inputCall: name == "request_user_input" ? try? payload.decode(String.self, forKey: .callID) : nil)
        case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
            kind = .output(callID: try? payload.decode(String.self, forKey: .callID))
        case ("event_msg", "error"), ("event_msg", "stream_error"):
            let info = (try? payload.decode(String.self, forKey: .errorInfo))
                ?? (try? payload.decode([String: IgnoredValue].self, forKey: .errorInfo))?.keys.min()
            let signature = info ?? (try? payload.decode(String.self, forKey: .message))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            kind = .error(signature: signature.map { String($0.prefix(256)) },
                          fatal: type == "error")
        case ("event_msg", "agent_message"), ("event_msg", "agent_reasoning"), ("event_msg", "token_count"),
             ("event_msg", "exec_command_begin"), ("event_msg", "exec_command_end"):
            kind = .activity
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: payload, debugDescription: "Unmonitored event")
        }
        let timestamp = try record.decode(String.self, forKey: .timestamp)
        if let fractional = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp) {
            date = fractional
        } else {
            date = try Date.ISO8601FormatStyle().parse(timestamp)
        }
    }
}

private struct RolloutState {
    let id: String
    let project: String
    private(set) var task: MonitoredTask?
    private var errorCounts: [String: Int] = [:]
    private var inputCall: String?
    private var fatalError = false
    private var turnID: String?

    init(filename: String, header: Data) {
        let firstLine = header.prefix { $0 != 10 }
        let record = (try? JSONSerialization.jsonObject(with: firstLine)) as? [String: Any]
        let metadata = record?["payload"] as? [String: Any]
        id = metadata?["id"] as? String ?? filename
        project = (metadata?["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "未知项目"
    }

    mutating func apply(_ event: RolloutEvent) {
        switch event.kind {
        case let .started(id):
            task = MonitoredTask(id: self.id, project: project, phase: .running, lastActivity: event.date)
            turnID = id
            fatalError = false
            errorCounts.removeAll()
            inputCall = nil
        case let .ended(ending, phase):
            if let turnID, let ending, ending != turnID { return }
            let phase: MonitoredTask.Phase = fatalError ? .failed : phase
            if task == nil { task = MonitoredTask(id: id, project: project, phase: phase, lastActivity: event.date) }
            task?.phase = phase
            errorCounts.removeAll()
        case let .tool(waiting):
            guard task?.phase.active == true else { return }
            if let waiting {
                inputCall = waiting
                task?.phase = .waiting
            } else if inputCall == nil {
                task?.phase = .tool
            }
        case let .output(callID):
            guard task?.phase.active == true else { return }
            if inputCall == callID { inputCall = nil }
            if inputCall == nil { task?.phase = .running }
        case let .error(signature, fatal):
            guard task?.phase.active == true else { return }
            if let signature, !signature.isEmpty, task?.repeatedError == false {
                errorCounts[signature, default: 0] += 1
                if errorCounts[signature, default: 0] >= 3 {
                    task?.repeatedError = true
                    errorCounts.removeAll()
                }
            }
            if fatal { fatalError = true }
        case .activity:
            guard task?.phase.active == true else { return }
        }
        if let previous = task?.lastActivity { task?.lastActivity = max(event.date, previous) }
    }
}
