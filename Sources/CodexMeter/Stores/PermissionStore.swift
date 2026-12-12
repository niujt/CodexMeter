import Foundation
import Observation

extension Notification.Name {
    static let codexPermissionStoreDidChange = Notification.Name("CodexHealth.permissionStoreDidChange")
}

enum PermissionIngestResult: Equatable {
    case inserted
    case repeated
    case duplicate
}

@MainActor
@Observable
final class PermissionStore {
    static let shared = PermissionStore()

    private(set) var events: [CodexPermissionEvent] = []
    private(set) var errorMessage: String?
    @ObservationIgnored private var persistenceURL: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fileManager: FileManager
    // Reminders received with history disabled must stay in memory even if
    // the user enables history again before the five-minute deadline.
    @ObservationIgnored private var transientIDs = Set<String>()
    @ObservationIgnored private var hasStoredHistory = false

    private var retentionHours: Int {
        defaults.object(forKey: PermissionPreferences.retentionHoursKey) as? Int ?? 24
    }

    init(
        persistenceURL: URL? = nil,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) {
        self.defaults = defaults
        self.fileManager = fileManager
        self.persistenceURL = persistenceURL
        load()
        expireAndPrune()
    }

    func configure(persistenceURL: URL?) {
        guard self.persistenceURL != persistenceURL else { return }
        if retentionHours <= 0 && hasStoredHistory { persistAndNotify() }
        self.persistenceURL = persistenceURL
        events = []
        transientIDs.removeAll()
        hasStoredHistory = false
        errorMessage = nil
        load()
        expireAndPrune()
        NotificationCenter.default.post(name: .codexPermissionStoreDidChange, object: self)
    }

    var newCount: Int {
        events.lazy.filter { $0.status == .new && $0.receivedAt > Date.now.addingTimeInterval(-300) }.count
    }

    var recentEvents: [CodexPermissionEvent] {
        events.sorted { $0.receivedAt > $1.receivedAt }
    }

    @discardableResult
    func ingest(_ rawEvent: CodexPermissionEvent, now: Date = .now) -> PermissionIngestResult {
        let event = PermissionEventSanitizer.sanitize(rawEvent)
        guard event.schemaVersion == 1, event.eventType == "codex.permission.request" else {
            return .duplicate
        }

        expireAndPrune(now: now, persist: false)
        if let index = events.firstIndex(where: { $0.eventId == event.eventId }) {
            let previous = events[index]
            events[index].lastSeenAt = now
            if now.timeIntervalSince(previous.lastSeenAt) <= 30 {
                persistAndNotify()
                return .duplicate
            }
            events[index].receivedAt = event.receivedAt
            events[index].project = event.project
            events[index].permission = event.permission
            events[index].codex = event.codex
            events[index].requiresUserInput = event.requiresUserInput
            events[index].approvalsReviewer = event.approvalsReviewer
            events[index].approvalRoute = event.approvalRoute
            events[index].reviewer = event.reviewer
            events[index].agentId = event.agentId
            events[index].agentType = event.agentType
            events[index].status = .new
            persistAndNotify()
            return .repeated
        }

        var stored = event
        stored.status = .new
        stored.lastSeenAt = now
        if retentionHours <= 0 { transientIDs.insert(stored.eventId) }
        events.insert(stored, at: 0)
        persistAndNotify()
        return .inserted
    }

    func markSeen(_ eventID: String) {
        guard let index = events.firstIndex(where: { $0.eventId == eventID }) else { return }
        events[index].status = .seen
        persistAndNotify()
    }

    func dismiss(_ eventID: String) {
        guard let index = events.firstIndex(where: { $0.eventId == eventID }) else { return }
        events[index].status = .dismissed
        persistAndNotify()
    }

    func markAllSeen() {
        for index in events.indices where events[index].status == .new {
            events[index].status = .seen
        }
        persistAndNotify()
    }

    func clearHistory() {
        events.removeAll()
        transientIDs.removeAll()
        persistAndNotify()
    }

    func expireAndPrune(now: Date = .now, persist: Bool = true) {
        let hours = retentionHours
        var changed = hours <= 0 && hasStoredHistory
        let expiry = now.addingTimeInterval(-300)
        let cutoff = now.addingTimeInterval(-Double(hours) * 3_600)
        let previousCount = events.count
        events.removeAll { event in
            if transientIDs.contains(event.eventId) { return event.receivedAt <= expiry }
            return hours <= 0 || event.receivedAt < cutoff
        }
        if events.count != previousCount {
            if !transientIDs.isEmpty { transientIDs.formIntersection(events.map(\.eventId)) }
            changed = true
        }
        for index in events.indices where events[index].status == .new && events[index].receivedAt <= expiry {
            events[index].status = .expired
            changed = true
        }
        if persist && changed { persistAndNotify() }
    }

    func nextMaintenanceDate(now: Date = .now) -> Date? {
        guard !events.isEmpty else { return nil }
        let hours = retentionHours
        return events.flatMap { event -> [Date] in
            let expiry = event.receivedAt.addingTimeInterval(300)
            if transientIDs.contains(event.eventId) { return [expiry] }
            guard hours > 0 else { return [now] }
            let retention = event.receivedAt.addingTimeInterval(Double(hours) * 3_600 + 0.001)
            return event.status == .new ? [expiry, retention] : [retention]
        }.min()
    }

    private func load() {
        guard let persistenceURL, fileManager.fileExists(atPath: persistenceURL.path) else { return }
        hasStoredHistory = true
        guard retentionHours > 0 else {
            // An empty JSON array has no history to clear. Never restore old
            // events, even transiently, when launching with history disabled.
            if let size = try? persistenceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size <= 2 { hasStoredHistory = false }
            return
        }
        do {
            let data = try Data(contentsOf: persistenceURL)
            events = try JSONDecoder().decode([CodexPermissionEvent].self, from: data)
                .map(PermissionEventSanitizer.sanitize)
                .sorted { $0.receivedAt > $1.receivedAt }
            hasStoredHistory = !events.isEmpty
        } catch {
            errorMessage = "权限提醒历史无法读取：\(error.localizedDescription)"
        }
    }

    private func persistAndNotify() {
        defer { NotificationCenter.default.post(name: .codexPermissionStoreDidChange, object: self) }
        let saving = retentionHours > 0
        if !saving {
            // A user action can precede the retention preference observer.
            events.removeAll { !transientIDs.contains($0.eventId) }
        }
        guard let persistenceURL else { return }
        let history = saving ? events.filter { !transientIDs.contains($0.eventId) } : []
        guard !history.isEmpty || hasStoredHistory else { return }
        do {
            try fileManager.createDirectory(
                at: persistenceURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = try JSONEncoder().encode(history)
            try data.write(to: persistenceURL, options: .atomic)
            hasStoredHistory = !history.isEmpty
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: persistenceURL.path)
            errorMessage = nil
        } catch {
            errorMessage = "权限提醒历史无法保存：\(error.localizedDescription)"
        }
    }
}
