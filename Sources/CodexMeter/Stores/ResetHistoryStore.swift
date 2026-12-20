import Foundation
import Observation

/// Shared across page visits, with durable history isolated by directory and account identity.
@MainActor
@Observable
final class ResetHistoryStore {
    typealias Loader = @Sendable (CodexDataContext, [ResetHistoryEvent]) async throws -> [ResetHistoryEvent]
    typealias BalanceLoader = @Sendable (CodexDataContext) async throws -> ResetCardBalance
    static let cacheLifetime: TimeInterval = 5 * 60

    private(set) var events: [ResetHistoryEvent] = []
    private(set) var balance: ResetCardBalance?
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var error: String?
    private(set) var loadedAt: Date?
    private(set) var hasSavedHistory = false
    private(set) var persistenceWarning: String?
    @ObservationIgnored private var contextID: String?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private let balanceLoader: BalanceLoader?
    @ObservationIgnored private var balanceCheckedAt: Date?
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let archive: ResetHistoryArchive?
    @ObservationIgnored private var partition: String?

    convenience init(archiveDirectory: URL? = nil) {
        let client = ResetHistoryClient()
        self.init(loader: { try await client.load(context: $0, knownEvents: $1) },
                  balanceLoader: { try await client.balance(context: $0) },
                  archiveDirectory: archiveDirectory)
    }

    init(loader: @escaping Loader, balanceLoader: BalanceLoader? = nil,
         archiveDirectory: URL? = nil,
         clock: @escaping () -> Date = { .now }) {
        self.loader = loader
        self.balanceLoader = balanceLoader
        self.clock = clock
        archive = archiveDirectory.map { ResetHistoryArchive(directory: $0) }
    }

    func synchronize(context: CodexDataContext?) {
        let nextID = context?.quotaScope?.id
        guard contextID != nextID else { return }
        loadTask?.cancel()
        loadTask = nil
        generation = UUID()
        contextID = nextID
        events = []
        balance = nil
        balanceCheckedAt = nil
        isLoading = false
        hasLoaded = false
        loadedAt = nil
        hasSavedHistory = false
        error = nil
        persistenceWarning = nil
        partition = context.flatMap(ResetHistoryArchive.partition(for:))
        if let archive, let partition {
            do {
                if let saved = try archive.load(partition: partition) {
                    events = ResetHistoryClient.sorted(saved.events)
                    loadedAt = saved.checkedAt
                    hasLoaded = true
                    hasSavedHistory = true
                }
            } catch {
                persistenceWarning = "本地历史暂时无法读取，将重新同步。"
            }
        }
    }

    func refresh(context: CodexDataContext?, force: Bool = false) async {
        synchronize(context: context)
        guard let context, context.quotaScope != nil else { return }
        if let loadTask { await loadTask.value; return }
        let now = clock()
        func isFresh(_ date: Date?) -> Bool {
            guard let date else { return false }
            return (0..<Self.cacheLifetime).contains(now.timeIntervalSince(date))
        }
        let needsHistory = force || !isFresh(loadedAt)
        let expired = balance?.nextExpiration.map { $0 <= now } ?? false
        let needsBalance = balanceLoader != nil && (force || expired || !isFresh(balanceCheckedAt))
        guard needsHistory || needsBalance else { return }

        let request = generation
        isLoading = true
        if needsHistory { error = nil }
        if needsBalance { balance = nil }
        // The request belongs to the shared store, so leaving the page can still populate its cache.
        let task = Task { [weak self] in
            guard let self, self.generation == request, !Task.isCancelled else { return }
            async let balance: Void = self.refreshBalance(context, request: request, needed: needsBalance)
            if needsHistory { await self.refreshEvents(context, request: request) }
            await balance
            guard self.generation == request else { return }
            self.isLoading = false
            self.loadTask = nil
        }
        loadTask = task
        await task.value
    }

    private func refreshBalance(_ context: CodexDataContext, request: UUID, needed: Bool) async {
        guard needed, let balanceLoader, generation == request, !Task.isCancelled else { return }
        let result = try? await balanceLoader(context)
        guard generation == request, !Task.isCancelled else { return }
        balance = result
        balanceCheckedAt = result == nil ? nil : clock()
    }

    private func refreshEvents(_ context: CodexDataContext, request: UUID) async {
        let knownEvents = events
        do {
            let loaded = try await loader(context, knownEvents)
            guard generation == request, !Task.isCancelled else { return }
            var merged = Dictionary(knownEvents.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            for event in loaded { merged[event.id] = event }
            events = ResetHistoryClient.sorted(merged.values)
            hasLoaded = true
            loadedAt = clock()
            hasSavedHistory = false
            if let archive, let partition, let checkedAt = loadedAt {
                do {
                    try archive.save(events: events, checkedAt: checkedAt, partition: partition)
                    persistenceWarning = nil
                    hasSavedHistory = true
                } catch {
                    persistenceWarning = "记录已读取，但本地保存失败；请检查应用数据目录是否可写。"
                }
            }
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            if (error as? URLError)?.code == .timedOut {
                self.error = hasLoaded ? "同步超时，已保留本地历史，稍后可刷新重试。" : "读取超时，请稍后刷新重试。"
            } else {
                self.error = hasLoaded ? "同步失败，已保留本地历史：\(error.localizedDescription)" : error.localizedDescription
            }
        }
    }
}
