import Foundation
import Observation
import WidgetKit

extension Notification.Name {
    static let codexHealthUsageDidRefresh = Notification.Name("codexHealthUsageDidRefresh")
}

struct UsageRefreshFeedback: Equatable {
    enum Outcome { case newSample, noNewSample, incomplete, failed }
    let outcome: Outcome
    let checkedAt: Date
    var detail: String? = nil

    var message: String {
        switch outcome {
        case .newSample: "发现新额度采样"
        case .noNewSample: "检查完成，暂无新额度采样"
        case .incomplete: "读取不完整，请查看提示"
        case .failed: "刷新失败，请查看提示"
        }
    }

    static func completed(previous: UsageSnapshot, loaded: UsageSnapshot, checkedAt: Date,
                          hasWarning: Bool) -> Self {
        // A successful file check or a Token-only event must never renew quota sampling time.
        let sample = loaded.mainRateSampledAt
        let valid = QuotaSampleState(percent: loaded.sevenDayRate?.usedPercent, sampledAt: sample,
                                    resetsAt: loaded.sevenDayRate?.resetsAt, now: checkedAt).recordedPercent != nil
        let newer = sample.map { $0 > (previous.mainRateSampledAt ?? .distantPast) } ?? false
        let outcome: Outcome = hasWarning ? .incomplete
            : (valid && newer && !loaded.mainRateIsCached ? .newSample : .noNewSample)
        return Self(outcome: outcome, checkedAt: checkedAt)
    }
}

@MainActor
@Observable
final class UsageStore {
    static let shared = UsageStore()
    let resetHistory: ResetHistoryStore
    private(set) var snapshot = UsageSnapshot.empty
    private(set) var context: CodexDataContext?
    private enum RefreshPhase { case idle, readingFiles, waitingForQuota }
    private var refreshPhase = RefreshPhase.idle
    var isRefreshing: Bool { refreshPhase != .idle }
    var isWaitingForQuota: Bool { refreshPhase == .waitingForQuota }
    private(set) var errorMessage: String?
    private(set) var refreshFeedback: UsageRefreshFeedback?
    private(set) var processedFiles = 0
    private(set) var totalFiles = 0
    private(set) var readFiles = 0
    private(set) var reusedFiles = 0
    private var hasCompleteSnapshot = false
    private(set) var lastSuccessfulRefresh: Date?
    @ObservationIgnored private var lastSuccessfulTokenDay: DateInterval?
    @ObservationIgnored private let reader: CodexUsageReader
    @ObservationIgnored private let quotaClient: LiveQuotaClient?
    @ObservationIgnored private var quotaTask: Task<LiveQuotaObservation, Error>?
    private var lastQuotaAttempt: Date?
    @ObservationIgnored private let folderAccess: CodexFolderAccess
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let effectsEnabled: Bool
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let monitor = CodexAccountMonitor()
    @ObservationIgnored private var loadTask: Task<UsageSnapshot, Error>?
    private var generation = UUID()

    init(reader: CodexUsageReader = CodexUsageReader(cacheDirectory: CodexUsageReader.defaultCacheDirectory()),
         folderAccess: CodexFolderAccess = CodexFolderAccess(), defaults: UserDefaults = .standard,
         effectsEnabled: Bool = true, clock: @escaping () -> Date = { .now }, quotaClient: LiveQuotaClient? = nil) {
        self.reader = reader
        self.quotaClient = quotaClient ?? (effectsEnabled ? LiveQuotaClient() : nil)
        self.folderAccess = folderAccess
        self.defaults = defaults
        self.effectsEnabled = effectsEnabled
        self.resetHistory = ResetHistoryStore(archiveDirectory: effectsEnabled ? ResetHistoryArchive.defaultDirectory() : nil)
        self.clock = clock
    }

    var loadingMessage: String {
        if isWaitingForQuota { return "本机用量已读取，正在查询账户额度…" }
        return totalFiles == 0 ? "正在查找用量文件…" : "检查文件：\(processedFiles) / \(totalFiles) · 实际读取 \(readFiles) 个 · 复用缓存 \(reusedFiles) 个"
    }
    var selectedCodexPath: String {
        if folderAccess.restoreError != nil { return "" }
        return (folderAccess.selectedURL ?? CodexDataSource.defaultRoot()).path
    }
    var dataSourceDescription: String { context?.source.home == nil ? "会话目录 · 本地 Token 统计" : "Codex 主目录 · 本地 Token 统计" }
    var accountStatus: String {
        if let error = folderAccess.restoreError { return error }
        guard let context else { return "等待检查登录状态" }
        if context.source.home == nil { return "仅会话目录，账户功能不可用" }
        return context.accountIdentity == nil ? "未识别 ChatGPT 账户，额度与预测暂停" : "已识别登录；刷新时查询账户额度，本地记录用于 Token 统计"
    }
    var quotaWaitingMessage: String {
        if folderAccess.restoreError != nil { return "请重新选择数据目录" }
        guard let context else { return "等待检查登录状态" }
        if context.source.home == nil { return "额度需选择 Codex 主目录" }
        return context.accountIdentity == nil ? "额度需登录 ChatGPT 账户" : "等待当前账户新采样"
    }
    var measuredVelocity: RateVelocity? {
        guard let scope = context?.quotaScope, let rate = snapshot.currentSevenDayRate(at: clock()) else { return nil }
        return RateHistory.weightedVelocity(scope: scope, resetsAt: rate.resetsAt, defaults: defaults, now: clock())
    }

    /// Invalidate before throttling: a login or directory change must not keep old quotas visible.
    @discardableResult
    func synchronizeContext() -> Bool {
        guard folderAccess.restoreError == nil else {
            loadTask?.cancel()
            quotaTask?.cancel()
            lastQuotaAttempt = nil
            lastSuccessfulTokenDay = nil
            lastSuccessfulRefresh = nil
            hasCompleteSnapshot = false
            generation = UUID()
            snapshot = .empty
            context = nil
            resetHistory.synchronize(context: nil)
            refreshPhase = .idle
            errorMessage = folderAccess.restoreError
            refreshFeedback = nil
            if effectsEnabled { PermissionAttentionService.shared.configure(paths: nil); publishWidget() }
            return false
        }
        let source = CodexDataSource(root: folderAccess.selectedURL ?? CodexDataSource.defaultRoot())
        let next = CodexDataContext.resolve(source: source, defaults: defaults, now: clock(),
            initialObservation: context?.source.id != source.id)
        guard next != context else { return false }
        loadTask?.cancel()
        quotaTask?.cancel()
        lastQuotaAttempt = nil
        generation = UUID()
        context = next
        resetHistory.synchronize(context: next)
        snapshot = .empty
        snapshot.dataPath = source.root.path
        QuotaRateCache.restore(into: &snapshot, scope: next.quotaScope, defaults: defaults, now: clock())
        hasCompleteSnapshot = false
        lastSuccessfulRefresh = nil
        lastSuccessfulTokenDay = nil
        refreshPhase = .idle
        processedFiles = 0; totalFiles = 0; readFiles = 0; reusedFiles = 0
        errorMessage = nil
        refreshFeedback = nil
        if effectsEnabled {
            PermissionAttentionService.shared.configure(paths: source.permissionPaths())
            watchAccount()
            publishWidget()
            NotificationCenter.default.post(name: .codexHealthUsageDidRefresh, object: self)
        }
        return true
    }

    private func watchAccount() {
        monitor.watch(home: context?.source.home) { [weak self] in
            guard let self else { return }
            let changed = self.synchronizeContext()
            if !changed { self.watchAccount() } // Reopen after atomic replacement or creation.
            if changed { Task { await self.refresh() } }
        }
    }

    func refreshIfNeeded() async {
        synchronizeContext()
        let now = clock()
        if let lastSuccessfulTokenDay, let lastSuccessfulRefresh,
           now >= lastSuccessfulTokenDay.start, now < lastSuccessfulTokenDay.end,
           RefreshPolicy.nextRefreshDate(lastAttempt: lastSuccessfulRefresh,
                                         interval: RefreshPolicy.interval(defaults: defaults), now: now) > now { return }
        await refreshCurrentContext(force: false, userInitiated: false)
    }

    func refresh(force: Bool = false, userInitiated: Bool = false) async {
        synchronizeContext()
        await refreshCurrentContext(force: force, userInitiated: userInitiated)
    }

    private func refreshCurrentContext(force: Bool, userInitiated: Bool) async {
        guard !isRefreshing else { return }
        guard let context else {
            if userInitiated { refreshFeedback = .init(outcome: .failed, checkedAt: clock(), detail: errorMessage) }
            return
        }
        let request = generation
        let now = clock()
        let tokenDay = reader.calendar.dateInterval(of: .day, for: now)
        refreshPhase = .readingFiles
        if userInitiated { refreshFeedback = nil }
        processedFiles = 0; totalFiles = 0; readFiles = 0; reusedFiles = 0
        let previous = snapshot
        let quotaTask: Task<LiveQuotaObservation, Error>?
        let quotaCheckDue = RefreshPolicy.nextRefreshDate(lastAttempt: lastQuotaAttempt,
                                                         interval: RefreshPolicy.interval(defaults: defaults), now: now) == now
        if let quotaClient, context.quotaScope != nil,
           userInitiated || force || quotaCheckDue {
            lastQuotaAttempt = now
            quotaTask = Task { try await quotaClient.load(context: context) }
        } else {
            quotaTask = nil
        }
        self.quotaTask = quotaTask
        let showsPartialResults = !hasCompleteSnapshot
        let reader = reader
        let partialProgress: (@Sendable (UsageSnapshot, Int, Int) async -> Void)?
        if showsPartialResults {
            partialProgress = { [weak self] partial, completed, _ in
                await self?.receivePartialSnapshot(partial, completed: completed, request: request)
            }
        } else {
            partialProgress = nil
        }
        let task = Task { [weak self] in
            try await reader.loadWithActivity(now: now, codexHome: context.source.root, force: force,
                quotaSince: context.quotaScope?.since ?? .distantFuture,
                onFileProgress: { [weak self] completed, total in
                    await self?.receiveFileProgress(completed: completed, total: total, request: request)
                }, onActivity: { [weak self] read, reused in
                    await self?.receiveActivity(read: read, reused: reused, request: request)
                }, onProgress: partialProgress)
        }
        loadTask = task
        defer {
            quotaTask?.cancel()
            if generation == request { refreshPhase = .idle; loadTask = nil; self.quotaTask = nil }
        }
        do {
            var loaded = try await task.value
            var quotaWarning: String?
            if let quotaTask {
                guard request == generation else { return }
                if synchronizeContext() { await refresh(force: force, userInitiated: userInitiated); return }
                guard request == generation else { return }
                var local = loaded
                QuotaRateCache.restoreMissing(into: &local, scope: context.quotaScope, defaults: defaults, now: clock())
                snapshot = local
                refreshPhase = .waitingForQuota
                do {
                    let observation = try await quotaTask.value
                    observation.apply(to: &loaded, now: clock())
                } catch {
                    if !(error is CancellationError) { quotaWarning = error.localizedDescription }
                }
            }
            guard request == generation else { return }
            if synchronizeContext() { await refresh(force: force, userInitiated: userInitiated); return }
            guard request == generation else { return }
            hasCompleteSnapshot = true
            let completedAt = clock()
            lastSuccessfulRefresh = completedAt
            lastSuccessfulTokenDay = tokenDay
            processedFiles = loaded.fileCount
            QuotaRateCache.restoreMissing(into: &loaded, scope: context.quotaScope, defaults: defaults, now: completedAt)
            snapshot = loaded
            QuotaRateCache.save(loaded, scope: context.quotaScope, defaults: defaults, now: completedAt)
            if let scope = context.quotaScope, let rate = snapshot.sevenDayRate {
                if !snapshot.mainRateIsCached, let sampledAt = snapshot.mainRateSampledAt {
                    RateHistory.append(rate, sampledAt: sampledAt, scope: scope, defaults: defaults, now: completedAt)
                }
                if effectsEnabled, snapshot.currentSevenDayRate(at: completedAt) != nil {
                    UsageNotifier.evaluate(rate, scope: scope, velocity: measuredVelocity)
                }
            }
            let cacheWarning = await reader.cacheWarning
            guard request == generation else { return }
            errorMessage = [snapshot.readWarning, cacheWarning, quotaWarning].compactMap { $0 }.joined(separator: "\n")
            if errorMessage?.isEmpty == true { errorMessage = nil }
            if effectsEnabled {
                publishWidget(tokenDay: tokenDay, forceReload: userInitiated)
                if snapshot != previous { NotificationCenter.default.post(name: .codexHealthUsageDidRefresh, object: self) }
            }
            if userInitiated {
                var feedback = UsageRefreshFeedback.completed(previous: previous, loaded: snapshot, checkedAt: clock(),
                                                              hasWarning: errorMessage != nil)
                feedback.detail = errorMessage
                refreshFeedback = feedback
            }
        } catch {
            guard request == generation else { return }
            if synchronizeContext() { await refresh(force: force, userInitiated: userInitiated); return }
            guard request == generation, !(error is CancellationError) else { return }
            snapshot = previous
            errorMessage = "读取失败，已保留当前目录的上次结果：\(error.localizedDescription)"
            if userInitiated { refreshFeedback = .init(outcome: .failed, checkedAt: clock(), detail: errorMessage) }
        }
    }

    private func publishWidget(tokenDay: DateInterval? = nil, forceReload: Bool = false) {
        let usage = WidgetUsageData(todayTokens: snapshot.today.total, weekTokens: snapshot.lastSevenDays.total,
            monthTokens: snapshot.thisMonth.total, contextTokens: snapshot.currentContextUsed,
            contextLimit: snapshot.contextWindow, ratePercent: snapshot.sevenDayRate?.usedPercent,
            rateWindowMinutes: snapshot.sevenDayRate?.windowMinutes, updatedAt: clock(),
            sampledAt: snapshot.mainRateSampledAt, rateResetsAt: snapshot.sevenDayRate?.resetsAt,
            sourceIncomplete: !hasCompleteSnapshot || snapshot.readWarning != nil, contextID: context?.id,
            quotaVelocity: measuredVelocity?.percentPerHour, tokenDay: tokenDay)
        do {
            try WidgetUsageCache.publish(usage, forceReload: forceReload) {
                if forceReload,
                   WidgetExtensionRecovery.refreshRegistrationAndReload() == noErr { return }
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetUsageCache.kind)
            }
        } catch { errorMessage = [errorMessage, "小组件缓存写入失败：\(error.localizedDescription)"].compactMap { $0 }.joined(separator: "\n") }
    }

    private func receiveActivity(read: Int, reused: Int, request: UUID) {
        guard request == generation else { return }
        readFiles = read; reusedFiles = reused
    }
    private func receiveFileProgress(completed: Int, total: Int, request: UUID) {
        guard request == generation else { return }
        processedFiles = completed; totalFiles = total
    }
    private func receivePartialSnapshot(_ partial: UsageSnapshot, completed: Int, request: UUID) {
        guard request == generation else { return }
        if completed > 0 {
            var partial = partial
            QuotaRateCache.restoreMissing(into: &partial, scope: context?.quotaScope, defaults: defaults, now: clock())
            snapshot = partial
        }
    }

    func chooseCodexFolder() {
        do {
            guard try folderAccess.chooseFolder() != nil else { return }
            synchronizeContext()
            Task { await refresh(force: true) }
        } catch { errorMessage = "无法保存目录授权：\(error.localizedDescription)" }
    }
    func requestCodexFolderIfNeeded() {
        guard folderAccess.selectedURL == nil else { return }
        chooseCodexFolder()
    }
}

struct CachedQuotaRate: Codable, Equatable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date
    let sampledAt: Date

    init(_ rate: RateWindow, sampledAt: Date) {
        usedPercent = rate.usedPercent
        windowMinutes = rate.windowMinutes
        resetsAt = rate.resetsAt
        self.sampledAt = sampledAt
    }

    var rateWindow: RateWindow {
        RateWindow(usedPercent: usedPercent, windowMinutes: windowMinutes, resetsAt: resetsAt)
    }
}

struct QuotaRateCachePayload: Codable, Equatable {
    var main: CachedQuotaRate?
    var spark: CachedQuotaRate?
}

enum QuotaRateCache {
    // Legacy global quota values have no directory/account provenance and are ignored.
    static func key(for scope: QuotaScope) -> String { "codexMeter.quotaRateCache.v3." + scope.id }

    static func save(_ snapshot: UsageSnapshot, scope: QuotaScope? = nil, defaults: UserDefaults = .standard, now: Date = .now) {
        guard let scope else { return }
        let key = key(for: scope)
        let existing = load(scope: scope, defaults: defaults)
        var payload = existing
        if let rate = snapshot.mainMenuRate, !snapshot.mainRateIsCached, rate.resetsAt > now,
           let sampledAt = snapshot.mainRateSampledAt, sampledAt >= scope.since, sampledAt <= now {
            payload.main = CachedQuotaRate(rate, sampledAt: sampledAt)
        }
        if let rate = snapshot.sparkRate, !snapshot.sparkRateIsCached, rate.resetsAt > now,
           let sampledAt = snapshot.sparkRateSampledAt, sampledAt >= scope.since, sampledAt <= now {
            payload.spark = CachedQuotaRate(rate, sampledAt: sampledAt)
        }
        guard payload != existing, let data = try? JSONEncoder().encode(payload) else { return }
        if defaults.data(forKey: key) != data { defaults.set(data, forKey: key) }
    }

    static func restore(into snapshot: inout UsageSnapshot, scope: QuotaScope? = nil, defaults: UserDefaults = .standard, now: Date = .now) {
        guard let scope else { return }
        let payload = load(scope: scope, defaults: defaults)
        if let main = valid(payload.main, scope: scope, now: now) {
            snapshot.mainMenuRate = main.rateWindow
            snapshot.mainRateIsCached = true
            snapshot.mainRateSampledAt = main.sampledAt
            snapshot.lastUpdated = main.sampledAt
        }
        if let spark = valid(payload.spark, scope: scope, now: now) {
            snapshot.sparkRate = spark.rateWindow
            snapshot.sparkRateIsCached = true
            snapshot.sparkRateSampledAt = spark.sampledAt
        }
    }

    static func restoreMissing(into snapshot: inout UsageSnapshot, scope: QuotaScope? = nil, defaults: UserDefaults = .standard, now: Date = .now) {
        guard let scope else { return }
        let payload = load(scope: scope, defaults: defaults)
        if let main = valid(payload.main, scope: scope, now: now),
           snapshot.mainMenuRate == nil || snapshot.mainRateSampledAt.map({ main.sampledAt > $0 }) == true {
            snapshot.mainMenuRate = main.rateWindow
            snapshot.mainRateIsCached = true
            snapshot.mainRateSampledAt = main.sampledAt
        }
        if snapshot.sparkRate == nil, let spark = valid(payload.spark, scope: scope, now: now) {
            snapshot.sparkRate = spark.rateWindow
            snapshot.sparkRateIsCached = true
            snapshot.sparkRateSampledAt = spark.sampledAt
        }
    }

    private static func load(scope: QuotaScope, defaults: UserDefaults) -> QuotaRateCachePayload {
        guard let data = defaults.data(forKey: key(for: scope)),
              let payload = try? JSONDecoder().decode(QuotaRateCachePayload.self, from: data) else {
            return QuotaRateCachePayload()
        }
        return payload
    }

    private static func valid(_ cached: CachedQuotaRate?, scope: QuotaScope, now: Date) -> CachedQuotaRate? {
        guard let cached, cached.resetsAt > now, cached.sampledAt >= scope.since, cached.sampledAt <= now,
              cached.usedPercent.isFinite, (0...100).contains(cached.usedPercent) else { return nil }
        return cached
    }
}
