import SwiftUI

@MainActor
@Observable
final class TaskMonitorNavigation {
    static let shared = TaskMonitorNavigation()
    var requested = false
}

struct TaskMonitorView: View {
    let store: UsageStore
    var compact = false
    var isVisible = true
    var openDetails: (() -> Void)?
    @State private var tasks: [MonitoredTask] = []
    @State private var loadedContext: String?
    @State private var error = false

    var body: some View {
        let current = loadedContext == store.context?.id ? tasks : []
        let now = Date.now
        let active = current.filter { $0.phase.active }.count
        let warnings = current.filter { $0.priority(at: now) == 0 }.count
        Group {
            if compact, let openDetails {
                Button(action: openDetails) {
                    HStack(spacing: 7) {
                        Image(systemName: "list.bullet.rectangle").foregroundStyle(DashboardPalette.secondaryInk)
                        Text("任务").fontWeight(.medium)
                        if let first = current.first, first.phase.active || warnings > 0 {
                            Text(first.project).lineLimit(1).truncationMode(.middle).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        Spacer(minLength: 4)
                        if store.context == nil || loadedContext != store.context?.id {
                            Text(store.context == nil ? "未选择目录" : "读取中…").foregroundStyle(.secondary)
                        } else if error {
                            Text("读取失败").foregroundStyle(.orange)
                        } else {
                            if warnings > 0 { Text("\(warnings) 异常").foregroundStyle(.orange) }
                            if active > 0 {
                                Circle().fill(.green).frame(width: 6, height: 6)
                                Text("\(active) 进行中")
                            } else if warnings == 0 {
                                Text("暂无进行中任务").foregroundStyle(.secondary)
                            }
                        }
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }
                    .font(.callout).frame(minHeight: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("查看全部任务和最近活动")
            } else {
                taskList(current, active: active, warnings: warnings, now: now)
            }
        }
        .task(id: isVisible ? store.context?.id : nil) {
            guard isVisible, let context = store.context else { return }
            while !Task.isCancelled {
                do {
                    let results = try await TaskMonitorReader.shared.read(source: context.source, includeTitles: !compact)
                    try Task.checkCancellation()
                    tasks = results
                    error = false
                } catch {
                    guard !Task.isCancelled else { return }
                    tasks = []
                    self.error = true
                }
                loadedContext = context.id
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func taskList(_ current: [MonitoredTask], active: Int, warnings: Int, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                DashboardTitle(title: "任务监控", subtitle: "近两天的本机任务，每 5 秒刷新一次。")
                Spacer()
                if let openDetails { Button("查看全部", action: openDetails) }
            }
            if store.context == nil {
                ContentUnavailableView("请先选择 Codex 数据目录", systemImage: "folder.badge.questionmark")
            } else if loadedContext != store.context?.id {
                ProgressView("正在读取近期任务…").frame(maxWidth: .infinity, minHeight: 180)
            } else if error {
                ContentUnavailableView("暂时无法读取任务记录", systemImage: "exclamationmark.triangle")
            } else if current.isEmpty {
                ContentUnavailableView("近两天暂无任务记录", systemImage: "list.bullet.rectangle")
            } else {
                DashboardPanel {
                    HStack(spacing: 24) {
                        MetricRow("近期任务", "\(current.count)")
                        Divider().frame(height: 32)
                        MetricRow("进行中", "\(active)")
                        Divider().frame(height: 32)
                        MetricRow("异常", "\(warnings)")
                        if warnings > 0 {
                            StatusTip(text: "需要关注", icon: "exclamationmark.triangle.fill", color: DashboardPalette.quotaColor(.red))
                        }
                    }
                }
                LazyVStack(spacing: 0) {
                    HStack(spacing: 16) {
                        Text("项目").frame(width: 180, alignment: .leading)
                        Text("对话标题").frame(maxWidth: .infinity, alignment: .leading)
                        Text("任务状态").frame(width: 160, alignment: .leading)
                        Text("最近活动").frame(width: 115, alignment: .trailing)
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(DashboardPalette.secondaryInk)
                    .padding(.vertical, 13)
                    ForEach(current) { task in
                        FlatDivider()
                        HStack(spacing: 16) {
                            Label(task.project, systemImage: "folder")
                                .lineLimit(1).truncationMode(.middle).help("\(task.project)\n\(task.id)")
                                .frame(width: 180, alignment: .leading)
                            Text(task.conversationTitle ?? "暂无标题")
                                .lineLimit(1).truncationMode(.tail)
                                .foregroundStyle(task.conversationTitle == nil ? DashboardPalette.secondaryInk : DashboardPalette.ink)
                                .help(task.conversationTitle ?? task.id)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(spacing: 6) {
                                Circle().fill(statusColor(for: task, at: now)).frame(width: 7, height: 7)
                                Text(task.stalled(at: now) ? "疑似卡住" : task.phase.rawValue)
                                if task.repeatedError { Text("重复报错").font(.caption) }
                            }
                            .foregroundStyle(task.priority(at: now) == 0 ? DashboardPalette.quotaColor(.red) : DashboardPalette.ink)
                            .frame(width: 160, alignment: .leading)
                            Text(task.lastActivity, style: .relative)
                                .monospacedDigit().foregroundStyle(DashboardPalette.secondaryInk)
                                .frame(width: 115, alignment: .trailing)
                                .accessibilityLabel("最近活动")
                        }
                        .font(.callout).padding(.vertical, 13)
                    }
                }
                .padding(.horizontal, 18).dashboardSurface()
            }
            Label("运行中连续 10 分钟无活动时提示疑似卡住，同一轮出现 3 次同类错误时提示重复报错。", systemImage: "info.circle")
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
        }
    }

    private func statusColor(for task: MonitoredTask, at now: Date) -> Color {
        if task.repeatedError || task.stalled(at: now) { return DashboardPalette.quotaColor(.red) }
        switch task.phase {
        case .running, .tool: return DashboardPalette.quotaColor(.green)
        case .waiting: return DashboardPalette.quotaColor(.yellow)
        case .failed: return DashboardPalette.quotaColor(.red)
        case .completed, .stopped: return .gray
        }
    }

}
