import Foundation
import CoreFoundation
import CryptoKit

actor CodexUsageReader {
    private static let cacheVersion = 6
    private static let parserVersion = 4
    private static let maximumRecordBytes = 16 * 1024 * 1024
    private struct FileFingerprint: Equatable, Codable {
        let path: String
        let modifiedAt: Date
        let size: Int
        let identity: String
        let createdAt: Date
    }

    private let fileManager: FileManager
    let calendar: Calendar
    private struct CachedFile: Codable {
        let fingerprint: FileFingerprint
        // Resume before EOF projection so trailing usage and aborts stay in their turn.
        let summary: SessionSummary
        let fragmentSummary: SessionSummary?
        let checkpoint: AppendCheckpoint
        let parserVersion: Int?

        var needsReparse: Bool {
            // Existing files can recover the billing breakdown on reparse.
            // Deleted files retain their old totals and have no billing breakdown.
            parserVersion != CodexUsageReader.parserVersion
        }
    }
    private struct AppendCheckpoint: Codable {
        let offset: Int
        let droppingOversizedLine: Bool
        let prefixDigest: Data
        let tailDigest: Data
    }
    private struct DirectoryEntry {
        let url: URL
        let isDirectory: Bool
        let isRegularFile: Bool
    }
    private struct CachedDirectory {
        let modifiedAt: Date
        let identity: String
        let entries: [DirectoryEntry]
    }
    private var directoryCache: [String: CachedDirectory] = [:]
    private var scannedFingerprints: [String: FileFingerprint] = [:]
    private var aggregateSnapshot: UsageSnapshot?
    private var aggregateFingerprints: [String: FileFingerprint] = [:]
    private var fileContributions: [String: FileContribution] = [:]
    private var sortedFiles: [URL] = []
    private var sortFingerprints: [String: FileFingerprint] = [:]
    private var aggregateQuotaSince: Date?
    private var loadInProgress = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var aggregateDate: Date?
    private var nextProjectionChangeAt: Date?

    private var fileCache: [String: CachedFile] = [:]
    private var cacheRoot: String?
    private var dirtyCachePaths = Set<String>()
    private var cacheManifestChanged = false
    private(set) var cacheWarning: String?
    private let cacheDirectory: URL?
    private struct DiskCache: Codable {
        let version: Int
        let root: String
        let calendarID: String
        let timeZoneID: String
        let paths: [String]
    }
    private struct DiskFileCache: Codable {
        let version: Int
        let root: String
        let calendarID: String
        let timeZoneID: String
        let file: CachedFile
    }
    private(set) var parsedFileCount = 0
    private(set) var reusedFileCount = 0
    private(set) var enumeratedEntryCount = 0
    private(set) var listedDirectoryCount = 0
    private(set) var incrementalFileCount = 0
    private(set) var readByteCount = 0
    private(set) var aggregatedBucketCount = 0
    private(set) var aggregatedQuotaEntryCount = 0
    private(set) var reusedAggregateCount = 0
    private(set) var persistedSummaryCount = 0
    private(set) var finalizedSnapshotCount = 0
    private let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let wholeSecondFormatter = ISO8601DateFormatter()

    init(fileManager: FileManager = .default, calendar: Calendar = .current, cacheDirectory: URL? = nil) {
        self.fileManager = fileManager
        self.calendar = calendar
        self.cacheDirectory = cacheDirectory
    }

    static func defaultCacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CodexHealth/usage-summaries-v1", isDirectory: true)
    }

    static func sessionTitles(for ids: Set<String>, codexHome: URL?) async -> [String: String] {
        struct Entry: Decodable {
            let id: String
            let thread_name: String
        }

        guard !ids.isEmpty, let url = codexHome?.appendingPathComponent("session_index.jsonl"),
              let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true else { return [:] }
        var titles: [String: String] = [:]
        let decoder = JSONDecoder()
        do {
            for try await line in url.lines {
                if Task.isCancelled { return [:] }
                guard let entry = try? decoder.decode(Entry.self, from: Data(line.utf8)),
                      ids.contains(entry.id.lowercased()) else { continue }
                let title = entry.thread_name.trimmingCharacters(in: .whitespacesAndNewlines)
                titles[entry.id.lowercased()] = title.isEmpty ? nil : title
            }
        } catch {}
        return titles
    }

    private func cacheURL(for root: String) -> URL? {
        guard let cacheDirectory else { return nil }
        let key = SHA256.hash(data: Data(root.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent(key + ".plist")
    }

    private func fileCacheURL(in directory: URL, path: String) -> URL {
        let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key + ".plist")
    }

    private func restoreCache(for root: String) -> [String: CachedFile] {
        guard let url = cacheURL(for: root),
              let data = try? Data(contentsOf: url),
              let cache = try? PropertyListDecoder().decode(DiskCache.self, from: data),
              cache.version == Self.cacheVersion, cache.root == root,
              cache.calendarID == String(describing: calendar.identifier),
              cache.timeZoneID == calendar.timeZone.identifier else {
            cacheManifestChanged = true
            return [:]
        }
        let summariesDirectory = url.deletingPathExtension().appendingPathExtension("summaries")
        let decoder = PropertyListDecoder()
        var restored: [String: CachedFile] = [:]
        for path in cache.paths {
            guard let data = try? Data(contentsOf: fileCacheURL(in: summariesDirectory, path: path)),
                  let entry = try? decoder.decode(DiskFileCache.self, from: data),
                  entry.version == Self.cacheVersion, entry.root == root,
                  entry.calendarID == cache.calendarID, entry.timeZoneID == cache.timeZoneID,
                  entry.file.fingerprint.path == path else { continue }
            restored[path] = entry.file
        }
        if restored.count != cache.paths.count { cacheManifestChanged = true }
        return restored
    }

    private func persistCache(for root: String) {
        guard cacheManifestChanged || !dirtyCachePaths.isEmpty, let url = cacheURL(for: root) else { return }
        // Each changed session writes one summary; unchanged summaries stay untouched.
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let summariesDirectory = url.deletingPathExtension().appendingPathExtension("summaries")
            if !dirtyCachePaths.isEmpty {
                try fileManager.createDirectory(at: summariesDirectory, withIntermediateDirectories: true)
            }
            let calendarID = String(describing: calendar.identifier)
            let timeZoneID = calendar.timeZone.identifier
            for path in dirtyCachePaths.sorted() {
                guard let cached = fileCache[path] else {
                    dirtyCachePaths.remove(path)
                    continue
                }
                let fileURL = fileCacheURL(in: summariesDirectory, path: path)
                let payload = DiskFileCache(version: Self.cacheVersion, root: root,
                    calendarID: calendarID, timeZoneID: timeZoneID, file: cached)
                try encoder.encode(payload).write(to: fileURL, options: .atomic)
                persistedSummaryCount += 1
                dirtyCachePaths.remove(path)
            }
            if cacheManifestChanged {
                let payload = DiskCache(version: Self.cacheVersion, root: root,
                    calendarID: calendarID, timeZoneID: timeZoneID, paths: fileCache.keys.sorted())
                try encoder.encode(payload).write(to: url, options: .atomic)
                cacheManifestChanged = false
            }
            cacheWarning = nil
        } catch {
            cacheWarning = "统计缓存保存失败，下次启动可能需要重新读取：\(error.localizedDescription)"
        }
    }

    func load(now: Date = .now, codexHome: URL? = nil, force: Bool = false, quotaSince: Date = .distantPast,
              onProgress: (@Sendable (UsageSnapshot, Int, Int) async -> Void)? = nil) async throws -> UsageSnapshot {
        try await loadWithActivity(now: now, codexHome: codexHome, force: force, quotaSince: quotaSince, onActivity: nil, onProgress: onProgress)
    }

    func loadWithActivity(now: Date = .now, codexHome: URL? = nil, force: Bool = false, quotaSince: Date = .distantPast,
                          onFileProgress: (@Sendable (Int, Int) async -> Void)? = nil,
                          onActivity: (@Sendable (Int, Int) async -> Void)?,
                          onProgress: (@Sendable (UsageSnapshot, Int, Int) async -> Void)? = nil) async throws -> UsageSnapshot {
        // Progress callbacks yield the actor. Serialize loads so a cancelled old
        // directory cannot mutate the new directory's parser cache after yielding.
        if loadInProgress {
            await withCheckedContinuation { loadWaiters.append($0) }
        } else {
            loadInProgress = true
        }
        defer {
            if loadWaiters.isEmpty { loadInProgress = false }
            else { loadWaiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        let root = (codexHome ?? CodexDataSource.defaultRoot()).standardizedFileURL.resolvingSymlinksInPath()
        if cacheRoot != root.path {
            dirtyCachePaths = []
            cacheManifestChanged = false
            fileCache = restoreCache(for: root.path)
            cacheRoot = root.path
            cacheWarning = nil
            directoryCache = [:]
            sortedFiles = []
            sortFingerprints = [:]
            aggregateSnapshot = nil
            aggregateDate = nil
            fileContributions = [:]
        }
        if force { directoryCache = [:] }
        let files = try jsonlFiles(in: root)
        let paths = Set(files.map(\.path))
        let period = ProjectionPeriod(now: now, calendar: calendar, quotaSince: quotaSince)
        let speedWindowStart = now.addingTimeInterval(-RecentReplySpeed.windowSeconds)
        let timelineSince = max(period.thirtyDaysAgo, quotaSince)
        // Directory enumeration can return the physical path (such as /private/var)
        // even when the configured root uses its system alias.
        var rootPaths = [root.path]
        if let physicalPath = realpath(root.path, nil) {
            rootPaths.append(String(cString: physicalPath))
            free(physicalPath)
        }
        let rootIsArchive = root.pathComponents.contains("archived_sessions")
        let archivePrefixes = rootPaths.map { path in
            let rootPrefix = path.hasSuffix("/") ? path : path + "/"
            return rootIsArchive ? rootPrefix : rootPrefix + "archived_sessions/"
        }
        func isArchived(_ path: String) -> Bool {
            archivePrefixes.contains { path.hasPrefix($0) }
        }

        var missingArchives: [String: CachedFile] = [:]
        for path in Set(fileCache.keys).subtracting(paths) {
            guard let cached = fileCache[path] else { continue }
            let summary = cached.fragmentSummary ?? cached.summary
            // Keep recent project usage from previously read archives, including across app restarts.
            if isArchived(path), summary.buckets.contains(where: { $0.key.hour >= period.thirtyDaysAgo && $0.value.usage.total > 0 }) {
                missingArchives[path] = cached
            } else {
                fileCache[path] = nil
                dirtyCachePaths.remove(path)
                cacheManifestChanged = true
            }
        }
        parsedFileCount = 0
        reusedFileCount = 0
        incrementalFileCount = 0
        readByteCount = 0
        aggregatedBucketCount = 0
        aggregatedQuotaEntryCount = 0
        reusedAggregateCount = 0
        persistedSummaryCount = 0
        finalizedSnapshotCount = 0
        // Only reuse projections from a completed load with the same time and account boundaries.
        let sameHour = aggregateDate.map { date in
            now >= date && calendar.dateInterval(of: .hour, for: now)?.start == calendar.dateInterval(of: .hour, for: date)?.start
        } ?? false
        let canReuse = !force && aggregateSnapshot != nil && aggregateQuotaSince == quotaSince && sameHour
            && (nextProjectionChangeAt.map { now < $0 } ?? true)
        if canReuse, scannedFingerprints.count == files.count, scannedFingerprints == aggregateFingerprints,
           let previous = aggregateSnapshot, let date = aggregateDate,
           ![previous.primaryRate, previous.secondaryRate, previous.mainMenuRate, previous.sparkRate,
             previous.skydiveQuota?.weekly, previous.skydiveQuota?.fiveHour]
            .compactMap({ $0 }).contains(where: { $0.resetsAt > date && $0.resetsAt <= now }) {
            var reused = previous
            reused.replySpeedSamples = reused.replySpeedSamples.filter {
                $0.completedAt > speedWindowStart && $0.completedAt <= now
            }
            reusedFileCount = files.count
            reusedAggregateCount = files.count
            persistCache(for: root.path)
            await onActivity?(0, reusedFileCount)
            await onFileProgress?(files.count, files.count)
            await onProgress?(reused, files.count, files.count)
            try Task.checkCancellation()
            return reused
        }
        // Any incomplete refresh must not leave a reusable aggregate behind.
        aggregateSnapshot = nil
        let reusable = canReuse ? fileContributions : [:]
        fileContributions = [:]
        var contributions: [String: FileContribution] = [:]
        contributions.reserveCapacity(files.count)

        var snapshot = UsageSnapshot.empty
        snapshot.dataPath = root.path
        snapshot.dataDirectoryExists = fileManager.fileExists(atPath: root.path)
        snapshot.fileCount = files.count
        var latestRateEvent: (event: QuotaEvent, isPreferred: Bool)?
        var latestPreferredMainMenuRate: (window: RateWindow, timestamp: Date, limitID: String?)?
        var latestFallbackMainMenuRate: (window: RateWindow, timestamp: Date, limitID: String?)?
        var hasCanonicalQuotaObservation = false
        var latestSparkRateTimestamp = Date.distantPast
        var projects: [String: ProjectAccumulator] = [:]
        var todayProjects: [String: ProjectAccumulator] = [:]
        var monthProjects: [String: ProjectAccumulator] = [:]
        var models: [String: ModelAccumulator] = [:]
        var daily: [Date: Int] = [:]
        var presentSessionIDs = Set<String>()
        var cyclePointsBySession: [String: [QuotaCyclePoint]] = [:]

        func collectCyclePoints(_ points: [QuotaCyclePoint], sessionID: String) {
            guard !points.isEmpty else { return }
            // A session can span multiple files. Keep distinct segments, but
            // count an identical observation copied between files only once.
            if let previous = cyclePointsBySession[sessionID] {
                let seen = Set(previous)
                cyclePointsBySession[sessionID]?.append(contentsOf: points.filter { !seen.contains($0) })
            } else {
                cyclePointsBySession[sessionID] = points
            }
        }

        func accumulateUsage(_ value: FileContribution, projectPath: String, session: ProjectSessionIdentity,
                             status: ProjectModelSessionUsage.Status) {
            snapshot.today = snapshot.today + value.todayUsage
            snapshot.lastSevenDays = snapshot.lastSevenDays + value.weekUsage
            snapshot.thisMonth = snapshot.thisMonth + value.monthUsage
            if status == .deleted { snapshot.allTime = snapshot.allTime + value.deletedUsage }
            snapshot.recentRecords.append(contentsOf: value.records)
            for (date, count) in value.daily { daily[date, default: 0] += count }
            for (name, model) in value.models { models[name, default: .empty].merge(model) }
            if value.week.lastActive != nil { projects[projectPath, default: .empty].add(value.week, session: session, status: status) }
            if value.today.lastActive != nil { todayProjects[projectPath, default: .empty].add(value.today, session: session, status: status) }
            if value.month.lastActive != nil { monthProjects[projectPath, default: .empty].add(value.month, session: session, status: status) }
        }

        var failedFiles = 0
        var malformedLines = 0
        var cycleTokens: [QuotaCycleKey: Int] = [:]
        var latestSampleByCycle: [QuotaCycleKey: RateTimelineEvent] = [:]
        var latestContextTimestamp = Date.distantPast
        var nextProjectionChange: Date?

        func recordFutureChange(at date: Date) {
            nextProjectionChange = min(nextProjectionChange ?? date, date)
        }

        // Codex follows the canonical quota even when a different model reports more recently.
        func observeRateEvent(_ rateEvent: QuotaEvent) {
            guard rateEvent.timestamp >= quotaSince else { return }
            guard rateEvent.timestamp <= now else {
                recordFutureChange(at: rateEvent.timestamp)
                return
            }
            let isPreferred = isCanonicalQuota(rateEvent.rateLimitID)
            if rateEvent.isSkydive || isPreferred, let kind = rateEvent.skydiveKind {
                let windows = rateEvent.isSkydive || kind == .shared ? [rateEvent.primaryRate, rateEvent.secondaryRate] : []
                snapshot.observeSkydive(SkydiveQuota(kind: kind, sampledAt: rateEvent.timestamp, windows: windows), at: now)
            }
            guard !rateEvent.isSkydive else { return }
            if isPreferred { hasCanonicalQuotaObservation = true }
            if shouldReplaceRateEvent(current: latestRateEvent, candidate: rateEvent, candidateIsPreferred: isPreferred) {
                latestRateEvent = (rateEvent, isPreferred)
                snapshot.primaryRate = activeRate(rateEvent.primaryRate, at: now)
                snapshot.primaryRateSampledAt = snapshot.primaryRate == nil ? nil : rateEvent.timestamp
                snapshot.secondaryRate = activeRate(rateEvent.secondaryRate, at: now)
            }
        }

        func finalizedSnapshot() -> UsageSnapshot {
            var snapshot = snapshot
            // Once the canonical bucket has been observed, an alternate bucket is
            // never a valid substitute for it. Right after a reset the canonical
            // bucket may not have produced a fresh event yet; showing no value is
            // safer than reporting another model's 0% usage as the main quota.
            let selectedMainMenuRate = latestPreferredMainMenuRate
                ?? (hasCanonicalQuotaObservation ? nil : latestFallbackMainMenuRate)
            snapshot.mainMenuRate = selectedMainMenuRate?.window
            snapshot.mainRateSampledAt = selectedMainMenuRate?.timestamp
            snapshot.selectedRateLimitID = selectedMainMenuRate?.limitID

            // Preserve exact reset boundaries, including multiple resets on one day.
            let selectedLimitID = snapshot.selectedRateLimitID
            snapshot.rateTimeline = latestSampleByCycle.compactMap { key, event -> RateTimelineEvent? in
                guard selectedLimitID == nil || key.limitID == selectedLimitID else { return nil }
                var event = event
                event.tokens = cycleTokens[key, default: 0]
                return event
            }.sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                if $0.resetsAt != $1.resetsAt { return $0.resetsAt > $1.resetsAt }
                return ($0.limitID ?? "") < ($1.limitID ?? "")
            }
            snapshot.recentRecords.sort {
                if $0.date != $1.date { return $0.date > $1.date }
                if $0.project != $1.project { return $0.project < $1.project }
                return $0.model < $1.model
            }
            snapshot.allProjects = ranked(projects)
            snapshot.topProjects = Array(snapshot.allProjects.prefix(4))
            snapshot.todayProjects = ranked(todayProjects)
            snapshot.monthProjects = ranked(monthProjects)
            var rankedModels: [ModelUsage] = models.map {
                ModelUsage(
                    name: $0.key,
                    tokens: $0.value.tokens,
                    requests: $0.value.requests,
                    averageTurnSeconds: $0.value.timedTurns > 0
                        ? $0.value.turnSeconds / Double($0.value.timedTurns)
                        : nil,
                    cacheHitRate: $0.value.cacheHitRate
                )
            }
            rankedModels.sort { left, right in
                if left.tokens != right.tokens { return left.tokens > right.tokens }
                return left.name < right.name
            }
            snapshot.panelModels = Array(rankedModels.prefix(4))
            snapshot.topModels = rankedModels
                .filter { !isSparkModel($0.name) }
                .prefix(4)
                .map { $0 }
            snapshot.dailyUsage = daily.map { DailyUsage(date: $0.key, tokens: $0.value) }.sorted { $0.date < $1.date }
            return snapshot
        }

        var lastPublished = Date.distantPast
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            if (onProgress != nil || onFileProgress != nil || onActivity != nil),
               index <= 1 || Date.now.timeIntervalSince(lastPublished) >= 0.3 {
                await onActivity?(parsedFileCount, reusedFileCount)
                await onFileProgress?(index, files.count)
                if let onProgress {
                    finalizedSnapshotCount += 1
                    await onProgress(finalizedSnapshot(), index, files.count)
                }
                try Task.checkCancellation()
                lastPublished = .now
            }
            let summary: SessionSummary
            var reusableContribution: FileContribution?
            do {
                let fingerprint = try scannedFingerprints[file.path] ?? fileFingerprint(for: file)
                if !force, let cached = fileCache[file.path], !cached.needsReparse, cached.fingerprint == fingerprint {
                    summary = displayedSummary(cached)
                    if aggregateFingerprints[file.path] != nil { reusableContribution = reusable[file.path] }
                    reusedFileCount += 1
                } else {
                    parsedFileCount += 1
                    try Task.checkCancellation()
                    let parsed = try parseSession(file, fingerprint: fingerprint,
                                                  cached: force ? nil : fileCache[file.path],
                                                  speedWindowStart: speedWindowStart)
                    // Do not cache a moving target; retry it on the next refresh.
                    if try fileFingerprint(for: file) == fingerprint {
                        if fileCache[file.path] == nil { cacheManifestChanged = true }
                        fileCache[file.path] = parsed
                        dirtyCachePaths.insert(file.path)
                    } else {
                        if fileCache[file.path] != nil { cacheManifestChanged = true }
                        fileCache[file.path] = nil
                        dirtyCachePaths.remove(file.path)
                    }
                    summary = displayedSummary(parsed)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedFiles += 1
                guard let cached = fileCache[file.path] else {
                    presentSessionIDs.insert(ProjectSessionIdentity(path: file.path, sessionID: nil).id)
                    continue
                }
                summary = displayedSummary(cached)
                reusedFileCount += 1
            }
            let session = ProjectSessionIdentity(path: file.path, sessionID: summary.sessionID)
            presentSessionIDs.insert(session.id)
            malformedLines += summary.malformedLines
            guard summary.latestEvent != nil || summary.latestQuotaEvent != nil else { continue }
            snapshot.sessionCount += 1
            snapshot.allTime = snapshot.allTime + summary.total
            for sample in summary.replySpeedSamples where sample.completedAt > speedWindowStart {
                if sample.completedAt > now {
                    recordFutureChange(at: sample.completedAt)
                } else {
                    snapshot.replySpeedSamples.append(sample)
                }
            }
            let contribution = reusableContribution ?? project(summary, period: period)
            if reusableContribution != nil { reusedAggregateCount += 1 }
            contributions[file.path] = contribution
            accumulateUsage(contribution, projectPath: summary.project, session: session,
                            status: isArchived(file.path) ? .archived : .active)
            if let event = summary.latestEvent, event.timestamp > latestContextTimestamp {
                latestContextTimestamp = event.timestamp
                snapshot.currentContextUsed = event.currentContextUsed
                snapshot.contextWindow = event.contextWindow
                snapshot.lastUpdated = event.timestamp
            }

            if let date = contribution.nextChange { recordFutureChange(at: date) }
            for (cycle, tokens) in contribution.cycleTokens { cycleTokens[cycle, default: 0] += tokens }
            collectCyclePoints(contribution.cyclePoints, sessionID: session.id)

            for sample in contribution.samples {
                observeRateEvent(sample.event)
                guard !sample.event.isSkydive else { continue }
                guard sample.event.timestamp >= timelineSince else { continue }
                guard let window = sample.event.weeklyWindow else { continue }
                if isSparkModel(sample.model) {
                    guard window.resetsAt > now else { continue }
                    if sample.event.timestamp >= latestSparkRateTimestamp {
                        snapshot.sparkRate = window
                        snapshot.sparkRateSampledAt = sample.event.timestamp
                        latestSparkRateTimestamp = sample.event.timestamp
                    }
                } else {
                    let key = QuotaCycleKey(sample.event, window)
                    if latestSampleByCycle[key].map({ $0.date < sample.event.timestamp }) ?? true {
                        latestSampleByCycle[key] = RateTimelineEvent(date: sample.event.timestamp,
                            usedPercent: window.usedPercent, resetsAt: window.resetsAt, limitID: sample.event.rateLimitID)
                    }
                    guard window.resetsAt > now else { continue }
                    let candidate = (window: window, timestamp: sample.event.timestamp, limitID: sample.event.rateLimitID)
                    if isCanonicalQuota(sample.event.rateLimitID) {
                        if latestPreferredMainMenuRate == nil || sample.event.timestamp > latestPreferredMainMenuRate!.timestamp {
                            latestPreferredMainMenuRate = candidate
                        }
                    } else if latestFallbackMainMenuRate == nil || sample.event.timestamp > latestFallbackMainMenuRate!.timestamp {
                        latestFallbackMainMenuRate = candidate
                    }
                }
            }
            if let event = summary.latestQuotaEvent { observeRateEvent(event) }
            if let event = summary.preferredRateEvent { observeRateEvent(event) }
        }

        if !files.isEmpty, failedFiles == files.count {
            throw UsageReadError.unavailable("所有会话文件均读取失败，已保留上次成功结果。")
        }
        for path in missingArchives.keys.sorted() {
            guard let cached = missingArchives[path] else { continue }
            let summary = cached.fragmentSummary ?? cached.summary
            let session = ProjectSessionIdentity(path: path, sessionID: summary.sessionID)
            if presentSessionIDs.contains(session.id) {
                // A restored or moved rollout still contributes through its current path.
                fileCache[path] = nil
                dirtyCachePaths.remove(path)
                cacheManifestChanged = true
            } else {
                let previous = aggregateFingerprints[path] == nil ? reusable[path] : nil
                let deleted = previous ?? project(summary, period: period, deleted: true)
                contributions[path] = deleted
                if let date = deleted.nextChange { recordFutureChange(at: date) }
                collectCyclePoints(deleted.cyclePoints, sessionID: session.id)
                accumulateUsage(deleted, projectPath: summary.project, session: session, status: .deleted)
            }
        }
        if failedFiles > 0 || malformedLines > 0 {
            snapshot.readWarning = "部分数据不完整：\(failedFiles) 个文件读取失败，\(malformedLines) 条记录无法解析；读取失败的文件优先沿用缓存。"
        }

        // Publish history only after reconciling live files and cached archives.
        for key in cyclePointsBySession.keys.sorted() {
            snapshot.quotaCyclePoints.append(contentsOf: cyclePointsBySession[key] ?? [])
        }
        finalizedSnapshotCount += 1
        var result = finalizedSnapshot()
        if result.readWarning == nil {
            result.usageComparison = UsageComparison.make(records: result.recentRecords, now: now, calendar: calendar)
        }
        await onActivity?(parsedFileCount, reusedFileCount)
        await onFileProgress?(files.count, files.count)
        await onProgress?(result, files.count, files.count)
        try Task.checkCancellation()
        persistCache(for: root.path)
        if failedFiles == 0, scannedFingerprints.count == files.count,
           files.allSatisfy({ fileCache[$0.path]?.fingerprint == scannedFingerprints[$0.path] }) {
            aggregateSnapshot = result
            aggregateFingerprints = scannedFingerprints
            fileContributions = contributions
            aggregateDate = now
            aggregateQuotaSince = quotaSince
            nextProjectionChangeAt = nextProjectionChange
        }
        return result
    }

    // Fold event-level detail into one contribution per file. Retain exact hour
    // records and quota deltas for history; the menu needs only the latest sample per series.
    private func project(_ summary: SessionSummary, period: ProjectionPeriod, deleted: Bool = false) -> FileContribution {
        var result = FileContribution()
        for (key, bucket) in summary.buckets where key.hour <= period.now {
            aggregatedBucketCount += 1
            let usage = bucket.usage
            if key.hour >= period.sevenDaysAgo {
                result.week.add(bucket, model: key.model)
                result.daily[calendar.startOfDay(for: key.hour), default: 0] += usage.total
                result.models[key.model, default: .empty].add(bucket)
                result.weekUsage = result.weekUsage + usage
            }
            if key.hour >= period.startOfToday {
                result.today.add(bucket, model: key.model)
                result.todayUsage = result.todayUsage + usage
            }
            if key.hour >= period.thirtyDaysAgo {
                result.month.add(bucket, model: key.model)
                if deleted { result.deletedUsage = result.deletedUsage + usage }
                if usage.total > 0 {
                    result.records.append(UsageRecord(date: key.hour, project: summary.project, model: key.model, usage: usage))
                }
            }
            if let monthInterval = period.monthInterval, monthInterval.contains(key.hour), !deleted || key.hour >= period.thirtyDaysAgo {
                result.monthUsage = result.monthUsage + usage
            }
        }
        // Cached archives still contribute historical deltas. They must never
        // become the source of a current menu balance or a live rate sample.
        aggregatedQuotaEntryCount += summary.quotaUsage.count + summary.quotaSamples.count
        // Include the beginning of a weekly cycle crossing the history boundary.
        let historyStart = max(period.quotaSince, period.thirtyDaysAgo.addingTimeInterval(-7 * 86_400))
        var points: [QuotaUsageKey: QuotaCyclePoint] = [:]
        for (key, usage) in summary.quotaUsage where key.date >= period.quotaSince && !isSparkModel(key.model) {
            if key.date > period.now {
                result.noteFutureChange(at: key.date)
            } else {
                if !deleted, key.cycle.shortMinutes == nil { result.cycleTokens[key.cycle, default: 0] += usage.total }
                if key.date >= historyStart, usage.total > 0 {
                    points[key] = key.point(tokens: usage.total)
                }
            }
        }
        var latest: [QuotaSeriesKey: (order: Int, sample: QuotaSample)] = [:]
        for (order, sample) in summary.quotaSamples.values.enumerated() {
            let event = sample.event
            guard event.timestamp >= period.quotaSince else { continue }
            guard event.timestamp <= period.now else {
                result.noteFutureChange(at: event.timestamp)
                continue
            }
            if event.timestamp >= historyStart, !event.isSkydive, !isSparkModel(sample.model) {
                for case let rate? in [event.weeklyWindow, event.shortWindow]
                    where rate.resetsAt > event.timestamp && (0...100).contains(rate.usedPercent) {
                    let key = QuotaUsageKey(date: event.timestamp, model: sample.model,
                                            cycle: QuotaCycleKey(event, rate))
                    points[key, default: key.point()].used = rate.usedPercent
                }
            }
            guard !deleted, let window = event.weeklyWindow else { continue }
            let cycle = QuotaCycleKey(event, window)
            let series = QuotaSeriesKey(cycle: cycle, model: sample.model)
            if latest[series].map({ $0.sample.event.timestamp < event.timestamp }) ?? true {
                latest[series] = (order, sample)
            }
        }
        // Preserve the source iteration order for equal timestamps, including Spark's last-wins rule.
        result.samples = latest.values.sorted { $0.order < $1.order }.map { $0.sample }
        result.cyclePoints = points.values.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.minutes != $1.minutes { return $0.minutes < $1.minutes }
            if $0.resetsAt != $1.resetsAt { return $0.resetsAt < $1.resetsAt }
            if $0.limitID != $1.limitID { return ($0.limitID ?? "") < ($1.limitID ?? "") }
            if $0.tokens != $1.tokens { return $0.tokens < $1.tokens }
            return ($0.used ?? -1) < ($1.used ?? -1)
        }
        return result
    }

    private func ranked(_ values: [String: ProjectAccumulator]) -> [ProjectUsage] {
        values.map { path, project in
            ProjectUsage(path: path, tokens: project.tokens, sessions: project.sessions,
                         lastActive: project.lastActive, modelSessions: project.modelSessions.mapValues {
                            $0.values.sorted {
                                if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
                                if $0.lastActive != $1.lastActive { return $0.lastActive > $1.lastActive }
                                return $0.id < $1.id
                            }
                         }, modelCostBreakdowns: project.modelCostBreakdowns)
        }
            .sorted {
                if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
                if $0.lastActive != $1.lastActive { return ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
                return $0.path < $1.path
            }
    }

    private func jsonlFiles(in directory: URL) throws -> [URL] {
        enumeratedEntryCount = 0
        listedDirectoryCount = 0
        scannedFingerprints = [:]
        let sessionDirectories = Set(["sessions", "archived_sessions"])
        let isCodexRoot = CodexDataSource(root: directory, fileManager: fileManager).home != nil
        var files: [URL] = []
        var visited = Set<String>()
        func visit(_ folder: URL, isRoot: Bool) throws {
            try Task.checkCancellation()
            let attributes = try fileManager.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  let modifiedAt = attributes[.modificationDate] as? Date else {
                throw UsageReadError.unavailable("所选路径不是目录。")
            }
            let identity = "\(attributes[.systemNumber] ?? 0)-\(attributes[.systemFileNumber] ?? 0)"
            visited.insert(folder.path)
            let entries: [DirectoryEntry]
            if let cached = directoryCache[folder.path], cached.modifiedAt == modifiedAt, cached.identity == identity {
                entries = cached.entries
            } else {
                listedDirectoryCount += 1
                entries = try fileManager.contentsOfDirectory(at: folder,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]).compactMap { url in
                        if isRoot && isCodexRoot && !sessionDirectories.contains(url.lastPathComponent) { return nil }
                        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                        // Never traverse links out of the selected data tree.
                        guard values.isSymbolicLink != true else { return nil }
                        return DirectoryEntry(url: url, isDirectory: values.isDirectory == true,
                                              isRegularFile: values.isRegularFile == true)
                    }
                directoryCache[folder.path] = CachedDirectory(modifiedAt: modifiedAt, identity: identity, entries: entries)
            }
            for entry in entries {
                enumeratedEntryCount += 1
                if entry.isDirectory {
                    try visit(entry.url, isRoot: false)
                } else if entry.isRegularFile && entry.url.pathExtension == "jsonl" {
                    files.append(entry.url)
                    scannedFingerprints[entry.url.path] = try? fileFingerprint(for: entry.url)
                }
            }
        }
        try visit(directory, isRoot: true)
        directoryCache = directoryCache.filter { visited.contains($0.key) }
        // Metadata is fetched once per file, never from inside the sort comparator.
        if scannedFingerprints.count == files.count, scannedFingerprints == sortFingerprints,
           sortedFiles.count == files.count { return sortedFiles }
        sortedFiles = files.sorted {
            let left = scannedFingerprints[$0.path]?.modifiedAt ?? .distantPast
            let right = scannedFingerprints[$1.path]?.modifiedAt ?? .distantPast
            return left == right ? $0.path < $1.path : left > right
        }
        sortFingerprints = scannedFingerprints
        return sortedFiles
    }

    private func fileFingerprint(for file: URL) throws -> FileFingerprint {
        let attributes = try fileManager.attributesOfItem(atPath: file.path)
        guard let modifiedAt = attributes[.modificationDate] as? Date,
              let createdAt = attributes[.creationDate] as? Date,
              let size = attributes[.size] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw UsageReadError.unavailable("无法读取会话文件属性。")
        }
        return FileFingerprint(path: file.path, modifiedAt: modifiedAt, size: size.intValue,
                               identity: "\(attributes[.systemNumber] ?? 0)-\(inode)", createdAt: createdAt)
    }

    private func displayedSummary(_ cached: CachedFile) -> SessionSummary {
        var result = cached.fragmentSummary ?? cached.summary
        finishModelTurn(into: &result)
        finishReplySpeed(into: &result)
        return result
    }

    private func digest(_ handle: FileHandle, offset: Int, count: Int) throws -> Data {
        try handle.seek(toOffset: UInt64(offset))
        let bytes = try handle.read(upToCount: count) ?? Data()
        readByteCount += bytes.count
        guard bytes.count == count else { throw UsageReadError.unavailable("会话文件在读取期间发生变化。") }
        return Data(SHA256.hash(data: bytes))
    }

    private func parseSession(_ file: URL, fingerprint: FileFingerprint, cached: CachedFile?,
                              speedWindowStart: Date) throws -> CachedFile {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let guardSize = 4 * 1024
        var summary = SessionSummary(replySpeedStart: speedWindowStart)
        var offset = 0
        var droppingOversizedLine = false
        if let cached, !cached.needsReparse, fingerprint.size > cached.fingerprint.size,
           fingerprint.identity == cached.fingerprint.identity,
           fingerprint.createdAt == cached.fingerprint.createdAt,
           fingerprint.modifiedAt >= cached.fingerprint.modifiedAt,
           cached.checkpoint.offset <= cached.fingerprint.size {
            let length = min(guardSize, cached.fingerprint.size)
            let prefix = try digest(handle, offset: 0, count: length)
            let tail = try digest(handle, offset: cached.fingerprint.size - length, count: length)
            if prefix == cached.checkpoint.prefixDigest && tail == cached.checkpoint.tailDigest {
                summary = cached.summary
                offset = cached.checkpoint.offset
                droppingOversizedLine = cached.checkpoint.droppingOversizedLine
                incrementalFileCount += 1
            }
        }
        summary.replySpeedStart = speedWindowStart
        summary.replySpeedSamples = summary.replySpeedSamples.filter { $0.completedAt > speedWindowStart }
        try handle.seek(toOffset: UInt64(offset))
        var buffer = Data()
        var scannedBytes = 0
        var position = offset
        var completedOffset = offset
        // Stop at the captured size so an active writer cannot prolong this refresh.
        while position < fingerprint.size {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: min(64 * 1024, fingerprint.size - position)) ?? Data()
            guard !chunk.isEmpty else { throw UsageReadError.unavailable("会话文件在读取期间被截断。") }
            readByteCount += chunk.count
            position += chunk.count
            buffer.append(chunk)
            var consumed = 0
            // A long partial line must not be rescanned from its start on every chunk.
            let scanStart = buffer.index(buffer.startIndex, offsetBy: scannedBytes)
            for newline in buffer[scanStart...].indices where buffer[newline] == 0x0A {
                let end = buffer.distance(from: buffer.startIndex, to: newline)
                if !droppingOversizedLine {
                    let start = buffer.index(buffer.startIndex, offsetBy: consumed)
                    let line = buffer[start..<newline]
                    if line.count <= Self.maximumRecordBytes {
                        consume(Data(line), into: &summary, isFinalFragment: false)
                    } else if !isCompactedRecord(line) {
                        summary.malformedLines += 1
                    }
                }
                droppingOversizedLine = false
                consumed = end + 1
            }
            if consumed > 0 {
                buffer.removeFirst(consumed)
                completedOffset = position - buffer.count
            }
            scannedBytes = buffer.count
            if droppingOversizedLine || buffer.count > Self.maximumRecordBytes {
                if !droppingOversizedLine, !isCompactedRecord(buffer) { summary.malformedLines += 1 }
                droppingOversizedLine = true
                buffer.removeAll(keepingCapacity: true)
                scannedBytes = 0
                completedOffset = position
            }
        }
        var fragmentSummary: SessionSummary?
        if !buffer.isEmpty, !droppingOversizedLine {
            var projected = summary
            consume(buffer, into: &projected, isFinalFragment: true)
            fragmentSummary = projected
        }
        if (fragmentSummary ?? summary).latestEvent == nil, summary.malformedLines > 0 {
            throw UsageReadError.unavailable("会话记录无法解析。")
        }
        let length = min(guardSize, fingerprint.size)
        let checkpoint = AppendCheckpoint(offset: completedOffset, droppingOversizedLine: droppingOversizedLine,
            prefixDigest: try digest(handle, offset: 0, count: length),
            tailDigest: try digest(handle, offset: fingerprint.size - length, count: length))
        return CachedFile(fingerprint: fingerprint, summary: summary, fragmentSummary: fragmentSummary,
                          checkpoint: checkpoint, parserVersion: Self.parserVersion)
    }

    private func isCompactedRecord(_ line: Data) -> Bool {
        // Codex writes the timestamp, optional ordinal, and record type before the payload.
        // Compaction payloads contain conversation history and do not contribute usage.
        let header = String(decoding: line.prefix(256), as: UTF8.self)
        return header.range(
            of: #"^\s*\{\s*"timestamp"\s*:\s*"[^"\\]*"\s*,\s*(?:"ordinal"\s*:\s*\d+\s*,\s*)?"type"\s*:\s*"compacted"\s*,\s*"payload"\s*:\s*\{"#,
            options: .regularExpression
        ) != nil
    }

    private func consume(_ line: Data, into summary: inout SessionSummary, isFinalFragment: Bool) {
        guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) else { return }
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            if !isFinalFragment { summary.malformedLines += 1 }
            return
        }
        guard let payload = json["payload"] as? [String: Any] else { return }
        let type = json["type"] as? String
        let payloadType = payload["type"] as? String
        switch (type, payloadType) {
        case ("session_meta", _):
            if let cwd = payload["cwd"] as? String { summary.project = cwd }
            if summary.sessionID == nil, let id = payload["id"] as? String, !id.isEmpty { summary.sessionID = id }
            return
        case ("turn_context", _):
            if let model = payload["model"] as? String, !model.isEmpty { summary.model = model }
            return
        case ("event_msg", "thread_settings_applied"):
            if let settings = payload["thread_settings"] as? [String: Any],
               let model = settings["model"] as? String, !model.isEmpty { summary.model = model }
            return
        case ("response_item", "message"):
            let role = payload["role"] as? String
            guard role == "user" || (role == "assistant" && payload["phase"] as? String == "final_answer") else { return }
        case ("event_msg", "token_count"), ("event_msg", "task_started"), ("event_msg", "task_complete"),
             ("event_msg", "task_aborted"), ("event_msg", "turn_aborted"):
            break
        default:
            return
        }
        let isTokenCount = type == "event_msg" && payloadType == "token_count"
        guard let rawDate = json["timestamp"] as? String,
              let date = timestampFormatter.date(from: rawDate) ?? wholeSecondFormatter.date(from: rawDate) else {
            if isTokenCount { summary.malformedLines += 1 }
            return
        }
        if isTokenCount {
            if let event = QuotaEvent(payload: payload, timestamp: date) {
                let weeklyWindow = event.weeklyWindow
                // A partial update of one window does not end its sibling.
                // Never carry either window into another quota bucket.
                if let weeklyWindow, !event.isSkydive {
                    summary.currentQuotaCycles[summary.model] = QuotaCycleKey(event, weeklyWindow)
                } else if summary.currentQuotaCycles[summary.model]?.limitID != event.rateLimitID || event.isSkydive {
                    summary.currentQuotaCycles[summary.model] = nil
                }
                if let short = event.shortWindow, !event.isSkydive {
                    if summary.currentShortCycles == nil { summary.currentShortCycles = [:] }
                    summary.currentShortCycles?[summary.model] = QuotaCycleKey(event, short)
                } else if summary.currentShortCycles?[summary.model]?.limitID != event.rateLimitID || event.isSkydive {
                    summary.currentShortCycles?[summary.model] = nil
                }
                let preferred = isCanonicalQuota(event.rateLimitID)
                if preferred { summary.hasCanonicalQuota = true }
                if !event.isSkydive, shouldReplaceRateEvent(current: summary.preferredRateEvent.map { ($0, isCanonicalQuota($0.rateLimitID)) }, candidate: event, candidateIsPreferred: preferred) {
                    summary.preferredRateEvent = event
                }
                if let window = weeklyWindow ?? event.shortWindow {
                    let quotaKey = QuotaSampleKey(model: summary.model, limitID: event.rateLimitID, resetsAt: window.resetsAt, date: date)
                    if summary.quotaSamples[quotaKey].map({ $0.event.timestamp <= date }) ?? true {
                        summary.quotaSamples[quotaKey] = QuotaSample(event: event, model: summary.model)
                    }
                }
                if summary.latestQuotaEvent == nil || date >= summary.latestQuotaEvent!.timestamp { summary.latestQuotaEvent = event }
            }
            guard let event = TokenEvent(payload: payload, timestamp: date) else {
                if let info = payload["info"], !(info is NSNull) {
                    summary.malformedLines += 1
                    summary.previousHasCostBreakdown = false
                }
                return
            }
            let hour = calendar.dateInterval(of: .hour, for: date)?.start ?? date
            let previous = summary.previousUsage
            // A lower cumulative total begins a new counter segment (e.g. reset).
            let reset = event.total.total < (previous?.total ?? 0)
            let delta = previous.map { reset ? event.total : event.total - $0 } ?? event.total
            for case let cycle? in [summary.currentQuotaCycles[summary.model], summary.currentShortCycles?[summary.model]]
                where date < cycle.resetsAt {
                let key = QuotaUsageKey(date: date, model: summary.model, cycle: cycle)
                summary.quotaUsage[key, default: TokenUsage()] = summary.quotaUsage[key, default: TokenUsage()] + delta
            }
            if let pending = summary.pendingReply, date >= pending.startedAt {
                let reliableBaseline = previous != nil && summary.previousHasOutputUsage
                let countersConsistent = reset || event.total.output >= (previous?.output ?? 0)
                if event.hasOutputUsage, countersConsistent, reliableBaseline || event.isFirstUsage {
                    summary.pendingReply?.outputTokens += delta.output
                } else {
                    // A cumulative count without a baseline can include output
                    // from before this turn. Never turn it into a speed sample.
                    summary.pendingReply?.hasReliableUsage = false
                }
            }
            let key = UsageBucketKey(hour: hour, model: summary.model)
            let reliableBaseline = previous.map {
                reset || (summary.previousHasCostBreakdown == true
                    && event.total.input >= $0.input
                    && event.total.cachedInput >= $0.cachedInput
                    && event.total.output >= $0.output)
            } ?? true
            if delta.total > 0, event.hasCostBreakdown == true, reliableBaseline, delta.isValidCostBreakdown {
                let priced = summary.buckets[key]?.costBreakdown ?? TokenUsage()
                summary.buckets[key, default: UsageBucket()].costBreakdown = priced + delta
            }
            summary.previousHasCostBreakdown = event.hasCostBreakdown
            summary.previousUsage = event.total
            summary.previousHasOutputUsage = event.hasOutputUsage
            if summary.latestEvent == nil || date >= summary.latestEvent!.timestamp { summary.latestEvent = event }
            summary.total = summary.total + delta
            summary.buckets[key, default: UsageBucket()].usage = summary.buckets[key, default: UsageBucket()].usage + delta
            summary.buckets[key, default: UsageBucket()].lastActive = date
            if event.hasCacheUsage, summary.previousHasCacheUsage || previous == nil || event.total.total < (previous?.total ?? 0) {
                summary.buckets[key, default: UsageBucket()].cacheInput += delta.input
                summary.buckets[key, default: UsageBucket()].cachedInput += delta.cachedInput
            }
            summary.previousHasCacheUsage = event.hasCacheUsage
            return
        }
        if type == "response_item", payloadType == "message" {
            if payload["role"] as? String == "user" {
                finishModelTurn(into: &summary)
                summary.pendingTurn = PendingTurn(date: date, model: summary.model)
                if summary.pendingReply?.startedByTaskEvent != true || summary.pendingReply?.completedAt != nil {
                    startReply(at: date, taskEvent: false, summary: &summary)
                }
            } else if payload["role"] as? String == "assistant", payload["phase"] as? String == "final_answer" {
                markModelTurnCompleted(at: date, summary: &summary)
                if summary.pendingReply?.completedAt == nil { summary.pendingReply?.completedAt = date }
            }
        } else if type == "event_msg", payloadType == "task_started" {
            if summary.pendingTurn?.completedAt != nil { finishModelTurn(into: &summary) }
            startReply(at: date, taskEvent: true, summary: &summary)
        } else if type == "event_msg", payloadType == "task_complete" {
            // Older records may omit message phase; an explicit completion is a safe fallback.
            markModelTurnCompleted(at: date, summary: &summary)
            finishModelTurn(into: &summary)
            if summary.pendingReply?.completedAt == nil { summary.pendingReply?.completedAt = date }
            finishReplySpeed(into: &summary)
        } else if type == "event_msg", payloadType == "task_aborted" || payloadType == "turn_aborted" {
            summary.pendingTurn = nil
            summary.pendingReply = nil
        }
    }

    private func startReply(at date: Date, taskEvent: Bool, summary: inout SessionSummary) {
        finishReplySpeed(into: &summary)
        summary.pendingReply = PendingReply(startedAt: date, startedByTaskEvent: taskEvent)
    }

    private func finishReplySpeed(into summary: inout SessionSummary) {
        guard let pending = summary.pendingReply else { return }
        summary.pendingReply = nil
        guard let end = pending.completedAt, end > summary.replySpeedStart,
              pending.hasReliableUsage, pending.outputTokens > 0 else { return }
        guard let seconds = validTurnDuration(from: pending.startedAt, to: end) else { return }
        summary.replySpeedSamples.append(ReplySpeedSample(completedAt: end, outputTokens: pending.outputTokens, turnSeconds: seconds))
    }

    private func markModelTurnCompleted(at date: Date, summary: inout SessionSummary) {
        // Keep final-only records reversible until a task completion or next turn.
        // EOF rendering uses a copy; an appended abort can still discard this turn.
        if summary.pendingTurn?.completedAt == nil { summary.pendingTurn?.completedAt = date }
    }

    private func finishModelTurn(into summary: inout SessionSummary) {
        guard let pending = summary.pendingTurn else { return }
        summary.pendingTurn = nil
        guard let end = pending.completedAt,
              let duration = validTurnDuration(from: pending.date, to: end) else { return }
        let key = UsageBucketKey(hour: calendar.dateInterval(of: .hour, for: end)?.start ?? end, model: pending.model)
        summary.buckets[key, default: UsageBucket()].turnSeconds += duration
        summary.buckets[key, default: UsageBucket()].timedTurns += 1
        summary.buckets[key, default: UsageBucket()].lastActive = end
    }

    private func validTurnDuration(from start: Date, to end: Date) -> TimeInterval? {
        let duration = end.timeIntervalSince(start)
        return duration.isFinite && duration > 0 && duration <= 3_600 ? duration : nil
    }

    private func activeRate(_ rate: RateWindow?, at now: Date) -> RateWindow? {
        guard let rate, rate.resetsAt > now else { return nil }
        return rate
    }

    private func shouldReplaceRateEvent(
        current: (event: QuotaEvent, isPreferred: Bool)?,
        candidate: QuotaEvent,
        candidateIsPreferred: Bool
    ) -> Bool {
        guard let current else { return true }
        if current.isPreferred != candidateIsPreferred {
            return candidateIsPreferred
        }
        return candidate.timestamp > current.event.timestamp
    }
}

private struct QuotaEvent: Codable {
    let timestamp: Date
    let primaryRate: RateWindow?
    let secondaryRate: RateWindow?
    let rateLimitID: String?
    let planKind: SkydiveQuota.Kind?
    var isSkydive: Bool { SkydiveQuota.matches(rateLimitID) }
    var skydiveKind: SkydiveQuota.Kind? { isSkydive ? .independent : planKind }

    var weeklyWindow: RateWindow? {
        if primaryRate?.windowMinutes == 10_080 { return primaryRate }
        if secondaryRate?.windowMinutes == 10_080 { return secondaryRate }
        return nil
    }

    var shortWindow: RateWindow? {
        [primaryRate, secondaryRate].compactMap { $0 }.first { $0.windowMinutes == 480 }
    }

    init?(payload: [String: Any], timestamp: Date) {
        guard let limits = payload["rate_limits"] as? [String: Any] else { return nil }
        primaryRate = RateWindow(json: limits["primary"] as? [String: Any])
        secondaryRate = RateWindow(json: limits["secondary"] as? [String: Any])
        guard primaryRate != nil || secondaryRate != nil else { return nil }
        self.timestamp = timestamp
        let id = limits["limit_id"] as? String
        let namedSkydive = SkydiveQuota.matches(limits["limit_name"] as? String)
            || SkydiveQuota.matches(limits["metered_feature"] as? String)
        rateLimitID = namedSkydive ? "skydive" : id
        planKind = SkydiveQuota.Kind(plan: limits["plan_type"] as? String)
    }
}

private struct TokenEvent: Codable {
    let timestamp: Date
    let total: TokenUsage
    let currentContextUsed: Int
    let contextWindow: Int
    let hasCacheUsage: Bool
    let hasOutputUsage: Bool
    let isFirstUsage: Bool
    let hasCostBreakdown: Bool?

    init?(payload: [String: Any], timestamp: Date) {
        guard let info = payload["info"] as? [String: Any],
              let usage = info["total_token_usage"] as? [String: Any],
              let total = usage["total_tokens"] as? NSNumber, total.doubleValue.isFinite,
              total.doubleValue >= 0 else { return nil }

        self.timestamp = timestamp
        self.total = TokenUsage(
            input: usage.int("input_tokens"),
            cachedInput: usage.int("cached_input_tokens"),
            output: usage.int("output_tokens"),
            reasoningOutput: usage.int("reasoning_output_tokens"),
            total: usage.int("total_tokens")
        )
        self.hasCostBreakdown = ["input_tokens", "cached_input_tokens", "output_tokens", "total_tokens"].allSatisfy {
            guard let value = usage[$0] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return false }
            return value.intValue >= 0 && value.compare(NSNumber(value: value.intValue)) == .orderedSame
        } && self.total.isValidCostBreakdown
        self.hasCacheUsage = usage["input_tokens"] is NSNumber && usage["cached_input_tokens"] is NSNumber
        self.hasOutputUsage = usage["output_tokens"] is NSNumber && usage.int("output_tokens") >= 0
        let lastUsage = info["last_token_usage"] as? [String: Any]
        self.isFirstUsage = lastUsage?["output_tokens"] is NSNumber
            && lastUsage?["total_tokens"] is NSNumber
            && lastUsage?.int("output_tokens") == self.total.output
            && lastUsage?.int("total_tokens") == self.total.total
        self.currentContextUsed = lastUsage?.int("total_tokens") ?? 0
        self.contextWindow = info.int("model_context_window")
    }

}

private struct ProjectSessionIdentity {
    let id: String
    let label: String

    init(path: String, sessionID: String?) {
        let fileName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let fileID = UUID(uuidString: String(fileName.suffix(36)))?.uuidString
        let knownID = (sessionID ?? fileID)?.lowercased()
        id = knownID ?? path
        label = knownID ?? fileName
    }
}

private struct ProjectionPeriod {
    let now: Date
    let quotaSince: Date
    let startOfToday: Date
    let sevenDaysAgo: Date
    let thirtyDaysAgo: Date
    let monthInterval: DateInterval?

    init(now: Date, calendar: Calendar, quotaSince: Date) {
        self.now = now
        self.quotaSince = quotaSince
        let start = calendar.startOfDay(for: now)
        startOfToday = start
        sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: start) ?? start
        thirtyDaysAgo = calendar.date(byAdding: .day, value: -29, to: start) ?? start
        monthInterval = calendar.dateInterval(of: .month, for: now)
    }
}

/// In-memory only. The on-disk parser checkpoint remains independent of display time and account.
private struct FileContribution {
    var today = ProjectSessionRange()
    var week = ProjectSessionRange()
    var month = ProjectSessionRange()
    var todayUsage = TokenUsage()
    var weekUsage = TokenUsage()
    var monthUsage = TokenUsage()
    var deletedUsage = TokenUsage()
    var records: [UsageRecord] = []
    var daily: [Date: Int] = [:]
    var models: [String: ModelAccumulator] = [:]
    var cycleTokens: [QuotaCycleKey: Int] = [:]
    var cyclePoints: [QuotaCyclePoint] = []
    var samples: [QuotaSample] = []
    var nextChange: Date?

    mutating func noteFutureChange(at date: Date) {
        nextChange = min(nextChange ?? date, date)
    }
}

private struct QuotaSeriesKey: Hashable {
    let cycle: QuotaCycleKey
    let model: String
}

private struct ProjectSessionRange {
    struct ModelTotal {
        var tokens: Int
        var lastActive: Date
        var costBreakdown = TokenUsage()
    }

    var tokens = 0
    var lastActive: Date?
    var models: [String: ModelTotal] = [:]

    mutating func add(_ bucket: UsageBucket, model: String) {
        let count = bucket.usage.total
        tokens += count
        lastActive = max(lastActive ?? .distantPast, bucket.lastActive)
        guard count > 0 else { return }
        var total = models[model, default: ModelTotal(tokens: 0, lastActive: bucket.lastActive)]
        total.tokens += count
        total.costBreakdown = total.costBreakdown + (bucket.costBreakdown ?? TokenUsage())
        total.lastActive = max(total.lastActive, bucket.lastActive)
        models[model] = total
    }
}

private struct ProjectAccumulator {
    var tokens = 0
    var sessions = 0
    var lastActive: Date?
    var modelSessions: [String: [String: ProjectModelSessionUsage]] = [:]
    var modelCostBreakdowns: [String: TokenUsage] = [:]

    static let empty = Self()

    mutating func add(_ range: ProjectSessionRange, session: ProjectSessionIdentity,
                      status: ProjectModelSessionUsage.Status) {
        guard let date = range.lastActive else { return }
        tokens += range.tokens
        sessions += 1
        lastActive = max(lastActive ?? .distantPast, date)
        for (model, total) in range.models {
            modelCostBreakdowns[model, default: TokenUsage()] =
                modelCostBreakdowns[model, default: TokenUsage()] + total.costBreakdown
            var usage = modelSessions[model]?[session.id]
                ?? ProjectModelSessionUsage(id: session.id, label: session.label, tokens: 0,
                                            lastActive: total.lastActive, status: status)
            usage.tokens += total.tokens
            usage.lastActive = max(usage.lastActive, total.lastActive)
            if status == .active { usage.status = .active }
            modelSessions[model, default: [:]][session.id] = usage
        }
    }
}

private struct ModelAccumulator {
    var tokens = 0
    var requests = 0
    var turnSeconds = 0.0
    var timedTurns = 0
    var inputTokens = 0
    var cachedInputTokens = 0

    static let empty = Self()

    mutating func add(_ bucket: UsageBucket) {
        tokens += bucket.usage.total
        requests += bucket.timedTurns
        turnSeconds += bucket.turnSeconds
        timedTurns += bucket.timedTurns
        inputTokens += bucket.cacheInput
        cachedInputTokens += bucket.cachedInput
    }

    mutating func merge(_ other: Self) {
        tokens += other.tokens
        requests += other.requests
        turnSeconds += other.turnSeconds
        timedTurns += other.timedTurns
        inputTokens += other.inputTokens
        cachedInputTokens += other.cachedInputTokens
    }

    var cacheHitRate: Double? {
        guard inputTokens > 0 else { return nil }
        return Double(cachedInputTokens) / Double(inputTokens)
    }
}

private struct UsageBucketKey: Hashable, Codable {
    let hour: Date
    let model: String
}

private struct UsageBucket: Codable {
    var usage = TokenUsage()
    var costBreakdown: TokenUsage?
    var cacheInput = 0
    var cachedInput = 0
    var turnSeconds = 0.0
    var timedTurns = 0
    var lastActive = Date.distantPast
}

private struct QuotaCycleKey: Hashable, Codable {
    let limitID: String?
    let resetsAt: Date
    // Older cache entries contain weekly windows only.
    var shortMinutes: Int?

    init(_ event: QuotaEvent, _ window: RateWindow) {
        limitID = event.rateLimitID
        resetsAt = window.resetsAt
        shortMinutes = window.windowMinutes == 10_080 ? nil : window.windowMinutes
    }
}

private struct QuotaUsageKey: Hashable, Codable {
    let date: Date
    let model: String
    let cycle: QuotaCycleKey

    func point(tokens: Int = 0) -> QuotaCyclePoint {
        QuotaCyclePoint(date: date, minutes: cycle.shortMinutes ?? 10_080, resetsAt: cycle.resetsAt,
                        limitID: cycle.limitID, tokens: tokens)
    }
}

private struct QuotaSampleKey: Hashable, Codable {
    let model: String
    let limitID: String?
    let resetsAt: Date
    let date: Date
}

private struct QuotaSample: Codable {
    let event: QuotaEvent
    let model: String
}

private struct PendingTurn: Codable {
    let date: Date
    let model: String
    var completedAt: Date?
}

private struct SessionSummary: Codable {
    var project = ""
    var sessionID: String?
    var model = "其他"
    var previousUsage: TokenUsage?
    var previousHasCacheUsage = false
    var previousHasCostBreakdown: Bool?
    var previousHasOutputUsage = false
    var latestEvent: TokenEvent?
    var latestQuotaEvent: QuotaEvent?
    var preferredRateEvent: QuotaEvent?
    var total = TokenUsage()
    var buckets: [UsageBucketKey: UsageBucket] = [:]
    var quotaSamples: [QuotaSampleKey: QuotaSample] = [:]
    var currentQuotaCycles: [String: QuotaCycleKey] = [:]
    var currentShortCycles: [String: QuotaCycleKey]?
    var quotaUsage: [QuotaUsageKey: TokenUsage] = [:]
    var pendingTurn: PendingTurn?
    var pendingReply: PendingReply?
    var replySpeedSamples: [ReplySpeedSample] = []
    var replySpeedStart: Date
    var hasCanonicalQuota = false
    var malformedLines = 0
}

private struct PendingReply: Codable {
    let startedAt: Date
    let startedByTaskEvent: Bool
    var completedAt: Date?
    var outputTokens = 0
    var hasReliableUsage = true
}

enum UsageReadError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self { case .unavailable(let message): message }
    }
}

private extension Dictionary where Key == String, Value == Any {
    func int(_ key: String) -> Int {
        (self[key] as? NSNumber)?.intValue ?? 0
    }
}

private func isSparkModel(_ name: String) -> Bool {
    name.localizedCaseInsensitiveContains("spark")
}

private func isCanonicalQuota(_ limitID: String?) -> Bool {
    limitID?.localizedCaseInsensitiveCompare("codex") == .orderedSame
}

private extension RateWindow {
    init?(json: [String: Any]?) {
        guard let json,
              let percent = (json["used_percent"] as? NSNumber)?.doubleValue,
              let minutes = (json["window_minutes"] as? NSNumber)?.intValue,
              let reset = (json["resets_at"] as? NSNumber)?.doubleValue else { return nil }
        self.init(usedPercent: percent, windowMinutes: minutes, resetsAt: Date(timeIntervalSince1970: reset))
    }
}
