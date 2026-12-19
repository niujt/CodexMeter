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

/// The local source is independent of login, network availability and the lifetime of a quota request.
protocol LocalUsageReading: Actor {
    nonisolated var calendar: Calendar { get }
    var cacheWarning: String? { get }
    func loadWithActivity(now: Date, codexHome: URL?, force: Bool, quotaSince: Date,
                          onFileProgress: (@Sendable (Int, Int) async -> Void)?,
                          onActivity: (@Sendable (Int, Int) async -> Void)?,
                          onProgress: (@Sendable (UsageSnapshot, Int, Int) async -> Void)?) async throws -> UsageSnapshot
}

extension CodexUsageReader: LocalUsageReading {}

@MainActor
@Observable
final class UsageStore {
    static let shared = UsageStore()
    private static let grokKey = "codexMeter.quota.grokBuild"
    private(set) var usesGrok: Bool
    private(set) var grokLoading = false
    private(set) var grokMessage: String?
    private var grokQuota: GrokBuildQuota?
    private var grokAttempt: Date?
    private var grokRequest = UUID()
    @ObservationIgnored private let grokClient = GrokBuildClient()
    @ObservationIgnored var grokLoader: (() async throws -> GrokBuildQuota)?

    func selectGrok(_ enabled: Bool) {
        guard usesGrok != enabled else { return }
        usesGrok = enabled
        defaults.set(enabled, forKey: Self.grokKey)
        resetGrok()
        if enabled { quotaTask?.cancel() }
        if effectsEnabled { Task { await refresh(userInitiated: true) } }
    }

    private func resetGrok() {
        grokRequest = UUID()
        grokClient.finish(.failure(CancellationError()))
        grokQuota = nil
        grokAttempt = nil
        grokMessage = nil
        grokLoading = false
        publishSource()
    }

    func syncGrokLogin() {
        guard usesGrok else { return }
        resetGrok()
        Task { await refresh(userInitiated: true) }
    }

    private func publishSource() {
        guard effectsEnabled else { return }
        publishWidget()
        NotificationCenter.default.post(name: .codexHealthUsageDidRefresh, object: self)
    }

    func grokSample(at now: Date) -> QuotaSampleState {
        QuotaSampleState(percent: grokQuota?.used, sampledAt: grokQuota?.checked, resetsAt: grokQuota?.reset, now: now)
    }

    private func refreshGrok(force: Bool) async {
        guard !grokLoading, effectsEnabled || grokLoader != nil else { return }
        if !force, let attempt = grokAttempt, clock().timeIntervalSince(attempt) < 60 { return }
        grokLoading = true
        grokAttempt = clock()
        let request = grokRequest
        do {
            let result: GrokBuildQuota
            if let grokLoader { result = try await grokLoader() }
            else { result = try await grokClient.load() }
            guard request == grokRequest else { return }
            grokQuota = result
            grokMessage = nil
        } catch {
            guard request == grokRequest else { return }
            grokQuota = nil
            switch error {
            case GrokBuildClient.Failure.signIn: grokMessage = "请登录 Cursor 网页后同步额度。"
            case is DecodingError, URLError.cannotParseResponse: grokMessage = "没有可用的 Cursor Models 账期数据。"
            default: grokMessage = "用量查询失败，请稍后刷新。"
            }
        }
        grokLoading = false
        publishSource()
    }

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
    private var lastReadFailed = false
    @ObservationIgnored private var pendingQuota: LiveQuotaObservation?
    private(set) var lastSuccessfulRefresh: Date?
    @ObservationIgnored private var lastSuccessfulTokenDay: DateInterval?
    @ObservationIgnored private let reader: any LocalUsageReading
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

    init(reader: any LocalUsageReading = CodexUsageReader(cacheDirectory: CodexUsageReader.defaultCacheDirectory()),
         folderAccess: CodexFolderAccess = CodexFolderAccess(), defaults: UserDefaults = .standard,
         effectsEnabled: Bool = true, clock: @escaping () -> Date = { .now }, quotaClient: LiveQuotaClient? = nil) {
        usesGrok = defaults.bool(forKey: Self.grokKey)
        self.reader = reader
        self.quotaClient = quotaClient ?? (effectsEnabled ? LiveQuotaClient() : nil)
        self.folderAccess = folderAccess
        self.defaults = defaults
        self.effectsEnabled = effectsEnabled
        self.resetHistory = ResetHistoryStore(archiveDirectory: effectsEnabled ? ResetHistoryArchive.defaultDirectory() : nil)
        self.clock = clock
    }

    var loadingMessage: String {
        if isWaitingForQuota {
            return lastReadFailed ? "本机用量读取失败，正在查询账户额度…" : "本机用量已读取，正在查询账户额度…"
        }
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
            pendingQuota = nil
            lastReadFailed = false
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
        pendingQuota = nil
        lastReadFailed = false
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
        if usesGrok { await refreshGrok(force: false); return }
        synchronizeContext()
        let now = clock()
        if !lastReadFailed, let lastSuccessfulTokenDay, let lastSuccessfulRefresh,
           now >= lastSuccessfulTokenDay.start, now < lastSuccessfulTokenDay.end,
           RefreshPolicy.nextRefreshDate(lastAttempt: lastSuccessfulRefresh,
                                         interval: RefreshPolicy.interval(defaults: defaults), now: now) > now { return }
        await refreshCurrentContext(force: false, userInitiated: false)
    }

    func refresh(force: Bool = false, userInitiated: Bool = false) async {
        if usesGrok { await refreshGrok(force: force || userInitiated); return }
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
            quotaTask = Task { [weak self] in
                let observation = try await quotaClient.load(context: context)
                try Task.checkCancellation()
                self?.receiveQuota(observation, request: request)
                return observation
            }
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
            if generation == request {
                refreshPhase = .idle
                loadTask = nil
                self.quotaTask = nil
                pendingQuota = nil
            }
        }

        // The two sources can finish in either order. Only a directory/login
        // change invalidates both. A failed file scan must not cancel the quota.
        let local = await task.result
        guard request == generation else { return }
        if synchronizeContext() { await refresh(force: force, userInitiated: userInitiated); return }
        guard request == generation else { return }

        var usage: UsageSnapshot
        var localWarning: String?
        var cacheWarning: String?
        switch local {
        case .success(let loaded):
            usage = loaded
            hasCompleteSnapshot = true
            lastSuccessfulRefresh = clock()
            lastSuccessfulTokenDay = tokenDay
            processedFiles = loaded.fileCount
            localWarning = loaded.readWarning
            lastReadFailed = false
        case .failure(let error):
            // Roll back partial file progress only. Do not date old totals as today's.
            usage = previous
            lastReadFailed = true
            let detail = hasCompleteSnapshot ? "已保留当前目录的上次结果" : "暂无完整的本机统计"
            localWarning = "本机用量读取失败，\(detail)：\(error.localizedDescription)"
        }

        if quotaTask != nil {
            refreshPhase = .waitingForQuota
            snapshot = mergingQuota(into: usage, scope: context.quotaScope, at: clock())
        }
        if !lastReadFailed { cacheWarning = await reader.cacheWarning }
        let remote = await quotaTask?.result
        guard request == generation else { return }
        if synchronizeContext() { await refresh(force: force, userInitiated: userInitiated); return }
        guard request == generation else { return }

        let completedAt = clock()
        var quotaWarning: String?
        if case .failure(let error) = remote { quotaWarning = error.localizedDescription }
        let failed = lastReadFailed && pendingQuota == nil
        snapshot = failed ? previous : mergingQuota(into: usage, scope: context.quotaScope, at: completedAt)
        errorMessage = [localWarning, cacheWarning, quotaWarning].compactMap { $0 }.joined(separator: "\n")
        if errorMessage?.isEmpty == true { errorMessage = nil }
        if !failed {
            recordQuota(scope: context.quotaScope, at: completedAt)
            if effectsEnabled {
                publishWidget(forceReload: userInitiated)
                if snapshot != previous { NotificationCenter.default.post(name: .codexHealthUsageDidRefresh, object: self) }
            }
        }
        if userInitiated {
            var feedback = failed ? UsageRefreshFeedback(outcome: .failed, checkedAt: completedAt)
                : UsageRefreshFeedback.completed(previous: previous, loaded: snapshot, checkedAt: completedAt,
                                                 hasWarning: errorMessage != nil)
            feedback.detail = errorMessage
            refreshFeedback = feedback
        }
    }

    private func receiveQuota(_ observation: LiveQuotaObservation, request: UUID) {
        // LiveQuotaClient already checked the login again after the response.
        guard request == generation, let scope = context?.quotaScope,
              observation.sampledAt >= scope.since, observation.sampledAt <= clock() else { return }
        pendingQuota = observation
        if refreshPhase == .readingFiles {
            observation.apply(to: &snapshot, now: clock())
            if effectsEnabled { NotificationCenter.default.post(name: .codexHealthUsageDidRefresh, object: self) }
        }
    }

    private func mergingQuota(into local: UsageSnapshot, scope: QuotaScope?, at now: Date) -> UsageSnapshot {
        var result = local
        pendingQuota?.apply(to: &result, now: now)
        QuotaRateCache.restoreMissing(into: &result, scope: scope, defaults: defaults, now: now)
        return result
    }

    func cycleSamples() -> [QuotaCyclePoint] {
        guard let scope = context?.quotaScope else { return [] }
        return [10_080, 480, 300].flatMap { minutes in
            RateHistory.samples(scope: scope, defaults: defaults, minutes: minutes).compactMap { sample -> QuotaCyclePoint? in
                guard sample.date >= scope.since else { return nil }
                return QuotaCyclePoint(date: sample.date, minutes: minutes, resetsAt: sample.resetsAt,
                                       limitID: "codex", used: sample.usedPercent)
            }
        }
    }

    private func recordQuota(scope: QuotaScope?, at now: Date) {
        guard let scope else { return }
        QuotaRateCache.save(snapshot, scope: scope, defaults: defaults, now: now)
        if let live = pendingQuota {
            for case let rate? in [live.primary, live.secondary] where [300, 480].contains(rate.windowMinutes) {
                RateHistory.append(rate, sampledAt: live.sampledAt, scope: scope, defaults: defaults, now: now)
            }
        }
        guard let rate = snapshot.sevenDayRate else { return }
        if !snapshot.mainRateIsCached, let sampledAt = snapshot.mainRateSampledAt {
            RateHistory.append(rate, sampledAt: sampledAt, scope: scope, defaults: defaults, now: now)
        }
        if effectsEnabled, snapshot.currentSevenDayRate(at: now) != nil {
            UsageNotifier.evaluate(rate, scope: scope, velocity: measuredVelocity)
        }
    }

    var widgetUsage: WidgetUsageData {
        if usesGrok {
            return WidgetUsageData(todayTokens: 0, weekTokens: 0, monthTokens: 0, contextTokens: 0,
                contextLimit: 0, ratePercent: grokQuota?.used, rateWindowMinutes: nil,
                updatedAt: grokQuota?.checked ?? clock(), sampledAt: grokQuota?.checked,
                rateResetsAt: grokQuota?.reset, isGrokBuild: true)
        }
        return WidgetUsageData(todayTokens: snapshot.today.total, weekTokens: snapshot.lastSevenDays.total,
            monthTokens: snapshot.thisMonth.total, contextTokens: snapshot.currentContextUsed,
            contextLimit: snapshot.contextWindow, ratePercent: snapshot.sevenDayRate?.usedPercent,
            rateWindowMinutes: snapshot.sevenDayRate?.windowMinutes, updatedAt: clock(),
            sampledAt: snapshot.mainRateSampledAt, rateResetsAt: snapshot.sevenDayRate?.resetsAt,
            sourceIncomplete: lastReadFailed || !hasCompleteSnapshot || snapshot.readWarning != nil, contextID: context?.id,
            quotaVelocity: measuredVelocity?.percentPerHour, tokenDay: lastSuccessfulTokenDay)
    }

    private func publishWidget(forceReload: Bool = false) {
        do {
            try WidgetUsageCache.publish(widgetUsage, forceReload: forceReload) {
                if forceReload { WidgetExtensionRecovery.refreshRegistrationAndReload() }
                else { WidgetCenter.shared.reloadTimelines(ofKind: WidgetUsageCache.kind) }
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
            snapshot = mergingQuota(into: partial, scope: context?.quotaScope, at: clock())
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
    var skydive: SkydiveQuota?
}

enum QuotaRateCache {
    // Legacy global quota values have no directory/account provenance and are ignored.
    static func key(for scope: QuotaScope) -> String { "codexMeter.quotaRateCache.v3." + scope.id }

    static func save(_ snapshot: UsageSnapshot, scope: QuotaScope? = nil, defaults: UserDefaults = .standard, now: Date = .now) {
        guard let scope else { return }
        let key = key(for: scope)
        let existing = load(scope: scope, defaults: defaults)
        var payload = existing
        if let quota = snapshot.skydiveQuota, quota.sampledAt >= scope.since, quota.sampledAt <= now {
            payload.skydive = quota
        }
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
        if let quota = payload.skydive, quota.sampledAt >= scope.since {
            snapshot.observeSkydive(quota, at: now)
        }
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
        if let quota = payload.skydive, quota.sampledAt >= scope.since {
            snapshot.observeSkydive(quota, at: now)
        }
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
