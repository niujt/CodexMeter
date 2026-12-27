import Foundation
import Darwin
import Security
import WidgetKit
import CoreServices
import OSLog

/// Recover an extension left alive across an in-place app update. Never target
/// WidgetKit's host, another installation, another user, or a current process.
enum WidgetExtensionRecovery {
    private static let logger = Logger(subsystem: "com.codexmeter.CodexMeter", category: "WidgetRecovery")
    @MainActor private static var registrationReload: Task<Void, Never>?

    enum Request: Sendable { case launch, manual }
    enum Outcome: Sendable { case unchanged, registered, failed }

    struct CodeIdentity: Codable, Equatable, Sendable {
        let identifier: String
        let teamID: String?
        let hash: Data
    }

    struct Installation: Codable, Equatable, Sendable {
        let path: String
        let code: CodeIdentity
    }

    /// Keep synchronous Security, process and Launch Services work off the UI
    /// thread. A concurrent manual request can reuse a successful registration.
    @MainActor
    final class Coordinator {
        private let queue = DispatchQueue(label: "com.codexmeter.widget-recovery", qos: .utility)
        private let worker: @Sendable (Request) -> Outcome
        private let reload: @MainActor (Outcome) -> Void
        private var active: Task<Void, Never>?
        private var running: Request?
        private var pending: Request?

        init(worker: @escaping @Sendable (Request) -> Outcome, reload: @escaping @MainActor (Outcome) -> Void) {
            self.worker = worker
            self.reload = reload
        }

        @discardableResult
        func submit(_ request: Request) -> Task<Void, Never> {
            if let active {
                if request != running { pending = request }
                return active
            }
            running = request
            let task = Task { @MainActor in
                while let next = self.running {
                    let outcome: Outcome = await withCheckedContinuation { continuation in
                        self.queue.async { [worker = self.worker] in
                            continuation.resume(returning: worker(next))
                        }
                    }
                    self.reload(outcome)
                    if outcome == .registered && self.pending == .manual { self.pending = nil }
                    self.running = self.pending
                    self.pending = nil
                }
                self.active = nil
            }
            active = task
            return task
        }
    }

    @MainActor private static let coordinator = Coordinator(
        worker: { perform($0) }, reload: { reloadTimelines(after: $0) })

    // A local app-only restart can leave the running extension to WidgetKit.
    // This choice applies to the current launch only and never changes defaults.
    static func shouldRecoverOnLaunch(arguments: [String]) -> Bool {
        !arguments.contains("--keep-running-widget")
    }

    @MainActor
    static func recoverAfterUpdate() {
        guard shouldRecoverOnLaunch(arguments: ProcessInfo.processInfo.arguments) else { return }
        coordinator.submit(.launch)
    }

    @MainActor
    static func refreshRegistrationAndReload() {
        coordinator.submit(.manual)
    }

    @MainActor
    private static func reloadTimelines(after outcome: Outcome) {
        // Also replace archived views on ordinary launches and registration
        // failures, even if saveIfChanged did not publish another cache file.
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetUsageCache.kind)
        guard outcome == .registered else { return }
        registrationReload?.cancel()
        // Launch Services notifications reach Chrono asynchronously.
        registrationReload = Task { @MainActor in
            for delay in [2, 6] {
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetUsageCache.kind)
            }
        }
    }

    static func perform(_ request: Request, bundle: Bundle = .main) -> Outcome {
        guard bundle.bundleIdentifier == "com.codexmeter.CodexMeter",
              bundle.bundleURL.pathExtension == "app" else { return .failed }
        let key = "codexMeter.widget.lastRecoveredInstallation.v1"
        let defaults = UserDefaults.standard
        return reconcile(request, installation: {
            guard let plugins = bundle.builtInPlugInsURL,
                  let widget = Bundle(url: plugins.appendingPathComponent("CodexMeterWidget.appex")),
                  widget.bundleIdentifier == "com.codexmeter.CodexMeter.WidgetV4",
                  let path = widget.executableURL?.standardizedFileURL.path,
                  let code = installedCode(at: path),
                  code.identifier == widget.bundleIdentifier else { return nil }
            return Installation(path: path, code: code)
        }, previous: {
            guard let data = defaults.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(Installation.self, from: data)
        }, scan: { scanOutdatedProcesses(at: $0).complete }, register: {
            // Chrono needs the containing app, not just its extension.
            let status = LSRegisterURL(bundle.bundleURL as CFURL, true)
            if status != noErr { logger.error("Containing app registration failed: \(status)") }
            return status
        }, record: { installation in
            if let data = try? JSONEncoder().encode(installation) { defaults.set(data, forKey: key) }
        })
    }

    /// Cache only a complete scan followed by successful registration. A
    /// missing signature, failed inspection or partial scan must be retried.
    static func reconcile(_ request: Request, installation: () -> Installation?, previous: () -> Installation?,
                          scan: (String) -> Bool, register: () -> OSStatus, record: (Installation) -> Void) -> Outcome {
        if request == .manual { return register() == noErr ? .registered : .failed }
        guard let current = installation() else { return .failed }
        guard current != previous() else { return .unchanged }
        let complete = scan(current.path)
        guard register() == noErr else { return .failed }
        if complete { record(current) }
        return .registered
    }

    struct ProcessIdentity: Equatable {
        let pid: pid_t
        let executablePath: String
        let startedAt: Date
        let userID: uid_t
        let code: CodeIdentity
        var originalExecutablePath: String? = nil

        func requiresReplacement(at path: String, installedCode: CodeIdentity, userID: uid_t) -> Bool {
            pid > 1 && (executablePath == path || originalExecutablePath == path) && self.userID == userID
                && code.identifier == installedCode.identifier && code.teamID == installedCode.teamID
                && code.hash != installedCode.hash
        }
    }

    @discardableResult
    static func retireOutdatedProcesses(at path: String, installedCode override: CodeIdentity? = nil) -> [pid_t] {
        scanOutdatedProcesses(at: path, installedCode: override).retired
    }

    private static func scanOutdatedProcesses(at path: String, installedCode override: CodeIdentity? = nil)
        -> (retired: [pid_t], complete: Bool) {
        let estimated = Int(proc_listallpids(nil, 0))
        guard estimated > 0 else { return ([], false) }
        var pids = [pid_t](repeating: 0, count: estimated + 32)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return ([], false) }
        var complete = Int(count) < pids.count
        let userID = getuid()
        var retired: [pid_t] = []
        for pid in pids.prefix(Int(count)) {
            // Moving the old bundle into a backup changes proc_pidpath even
            // though this process was launched from the current installation.
            guard pid > 1, executablePath(pid) == path || originalExecutablePath(pid) == path else { continue }
            guard let process = identity(pid),
                  let installedCode = override ?? installedCode(at: path, processID: pid) else {
                complete = false
                continue
            }
            guard process.requiresReplacement(at: path, installedCode: installedCode, userID: userID) else { continue }
            // Recheck identity immediately before SIGTERM to avoid PID reuse.
            guard identity(pid) == process, kill(pid, SIGTERM) == 0 else {
                complete = false
                continue
            }
            retired.append(pid)
        }
        return (retired, complete)
    }

    static func executablePath(_ pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is the C expression (4 * MAXPATHLEN),
        // which Swift's Clang importer doesn't expose as a constant.
        var bytes = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = bytes.withUnsafeMutableBytes { buffer in
            proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
        }
        guard length > 0 else {
            // Sparkle unlinks the previous executable. proc_pidpath then returns
            // ENOENT although the extension is still running. The kernel's exec
            // path in KERN_PROCARGS2 survives replacement; never use argv[0].
            guard errno == ENOENT else { return nil }
            return originalExecutablePath(pid)
        }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func originalExecutablePath(_ pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var count = 0
        guard sysctl(&mib, 3, nil, &count, nil, 0) == 0,
              count > MemoryLayout<Int32>.size, count <= 1_048_576 else { return nil }
        var bytes = [UInt8](repeating: 0, count: count)
        guard sysctl(&mib, 3, &bytes, &count, nil, 0) == 0 else { return nil }
        guard let path = originalExecutablePath(from: Array(bytes.prefix(count))) else { return nil }
        // Foundation may launch through /var while proc_pidpath reports
        // /private/var. Resolve an existing installation before comparing paths;
        // retain the kernel path when an update has unlinked the executable.
        guard let canonical = realpath(path, nil) else { return path }
        defer { free(canonical) }
        return String(cString: canonical)
    }

    static func originalExecutablePath(from bytes: [UInt8]) -> String? {
        let path = bytes.dropFirst(MemoryLayout<Int32>.size).prefix { $0 != 0 }
        guard !path.isEmpty, path.first == UInt8(ascii: "/"),
              bytes.count > MemoryLayout<Int32>.size + path.count,
              let value = String(bytes: path, encoding: .utf8) else { return nil }
        return value
    }

    static func identity(_ pid: pid_t) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size)) == size,
              let path = executablePath(pid), let code = runningCode(pid) else { return nil }
        return ProcessIdentity(pid: pid, executablePath: path,
            startedAt: Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000),
            userID: info.pbi_uid, code: code, originalExecutablePath: originalExecutablePath(pid))
    }

    static func installedCode(at path: String, processID: pid_t? = nil) -> CodeIdentity? {
        var code: SecStaticCode?
        var attributes: [CFString: Any] = [:]
        if let processID {
            var architecture = proc_archinfo()
            let size = MemoryLayout<proc_archinfo>.size
            guard proc_pidinfo(processID, PROC_PIDARCHINFO, 0, &architecture, Int32(size)) == size else { return nil }
            // Compare the slice actually running, including Rosetta and arm64e
            // subtypes; a native default could otherwise retire current code.
            attributes[kSecCodeAttributeArchitecture] = architecture.p_cputype
            attributes[kSecCodeAttributeSubarchitecture] = architecture.p_cpusubtype
        }
        guard SecStaticCodeCreateWithPathAndAttributes(URL(fileURLWithPath: path) as CFURL, [], attributes as CFDictionary, &code) == errSecSuccess,
              let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let identifier = values[kSecCodeInfoIdentifier as String] as? String,
              let hash = values[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else { return nil }
        return CodeIdentity(identifier: identifier, teamID: values[kSecCodeInfoTeamIdentifier as String] as? String, hash: hash)
    }

    // Security's guest lookup also fails for an unlinked executable. Read the
    // kernel's live code-signing identity instead of consulting the replaced file.
    private typealias CodeSigningQuery = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer?, Int) -> Int32
    private static let codeSigningQuery: CodeSigningQuery? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops") else { return nil }
        return unsafeBitCast(symbol, to: CodeSigningQuery.self)
    }()

    private static func runningCode(_ pid: pid_t) -> CodeIdentity? {
        guard let query = codeSigningQuery else { return nil }
        var hash = [UInt8](repeating: 0, count: 20)
        guard query(pid, 5 /* CS_OPS_CDHASH */, &hash, hash.count) == 0,
              let identifier = signingString(pid, operation: 11 /* CS_OPS_IDENTITY */) else { return nil }
        return CodeIdentity(identifier: identifier, teamID: signingString(pid, operation: 14 /* CS_OPS_TEAMID */), hash: Data(hash))
    }

    private static func signingString(_ pid: pid_t, operation: UInt32) -> String? {
        guard let query = codeSigningQuery else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4_096)
        guard query(pid, operation, &bytes, bytes.count) == 0 else { return nil }
        let count = bytes[4..<8].reduce(0) { ($0 << 8) | Int($1) }
        guard count > 8, count <= bytes.count else { return nil }
        let value = bytes[8..<count].prefix { $0 != 0 }
        return value.isEmpty ? nil : String(bytes: value, encoding: .utf8)
    }
}
