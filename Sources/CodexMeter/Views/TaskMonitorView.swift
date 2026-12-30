import SwiftUI

@MainActor
@Observable
final class TaskMonitorNavigation {
    static let shared = TaskMonitorNavigation()
    var requested = false
}

enum TaskMonitorFilter: String, CaseIterable {
    case all = "全部"
    case active = "进行中"
    case attention = "异常"

    func includes(_ task: MonitoredTask, at date: Date) -> Bool {
        switch self {
        case .all: true
        case .active: task.phase.active
        case .attention: task.priority(at: date) == 0
        }
    }
}

struct TaskMonitorView: View {
    let store: UsageStore
    var compact = false
    var isVisible = true
    var openDetails: (() -> Void)?
    @State private var tasks: [MonitoredTask] = []
    @State private var loadedContext: String?
    @State private var error = false
    @State private var filter: TaskMonitorFilter = .all
    @State private var expandedTaskID: String?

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
                                Circle().fill(DashboardPalette.quotaColor(.green)).frame(width: 6, height: 6)
                                Text("\(active) 进行中")
                            } else if warnings == 0 {
                                Text("暂无进行中任务").foregroundStyle(.secondary)
                            }
                        }
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }
                    .font(.callout).frame(minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("查看全部任务和最近活动")
            } else {
                taskList(current, active: active, warnings: warnings, now: now)
            }
        }
        .task(id: isVisible ? store.context?.id : nil) {
            filter = .all
            expandedTaskID = nil
            guard isVisible, let context = store.context else { return }
            while !Task.isCancelled {
                do {
                    let results = try await TaskMonitorReader.shared.read(source: context.source, includeTitles: !compact)
                    try Task.checkCancellation()
                    tasks = results
                    if let expandedTaskID, !results.contains(where: { $0.id == expandedTaskID }) {
                        self.expandedTaskID = nil
                    }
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
        let visible = current.filter { filter.includes($0, at: now) }
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                DashboardTitle(title: "任务监控", subtitle: "近两天的本机任务，每 5 秒刷新一次。")
                Spacer()
                if let openDetails { Button("查看全部", action: openDetails) }
            }
            if store.context == nil {
                ContentUnavailableView {
                    Label("请先选择 Codex 数据目录", systemImage: "folder.badge.questionmark")
                } actions: {
                    Button("选择目录…") { store.chooseCodexFolder() }
                }
            } else if loadedContext != store.context?.id {
                ProgressView("正在读取近期任务…").frame(maxWidth: .infinity, minHeight: 180)
            } else if error {
                ContentUnavailableView("暂时无法读取任务记录", systemImage: "exclamationmark.triangle",
                                       description: Text("每 5 秒自动重试。请检查所选目录的访问权限。"))
            } else if current.isEmpty {
                ContentUnavailableView("近两天暂无任务记录", systemImage: "list.bullet.rectangle")
            } else {
                HStack {
                    Picker("任务状态", selection: $filter) {
                        Text("全部 \(current.count)").tag(TaskMonitorFilter.all)
                        Text("进行中 \(active)").tag(TaskMonitorFilter.active)
                        Text("异常 \(warnings)").tag(TaskMonitorFilter.attention)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                    .onChange(of: filter) { _, _ in expandedTaskID = nil }
                    Spacer()
                    if warnings > 0 {
                        Button { filter = .attention } label: {
                            StatusTip(text: "\(warnings) 项需要关注", icon: "exclamationmark.triangle.fill",
                                      color: DashboardPalette.quotaColor(.red))
                        }
                        .buttonStyle(.plain).help("只查看异常任务")
                    }
                }
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label("暂无\(filter.rawValue)任务", systemImage: "checkmark.circle")
                    } actions: {
                        Button("查看全部任务") { filter = .all }
                    }.frame(minHeight: 200)
                } else {
                    taskTable(visible, now: now)
                }
            }
            Label("执行或调用工具时连续 10 分钟无活动会提示疑似卡住。同一轮出现 3 次同类错误会提示重复报错。", systemImage: "info.circle")
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
        }
    }

    private func taskTable(_ visible: [MonitoredTask], now: Date) -> some View {
        LazyVStack(spacing: 0) {
            HStack(spacing: 16) {
                Text("项目").frame(width: 180, alignment: .leading)
                Text("对话标题").frame(maxWidth: .infinity, alignment: .leading)
                Text("任务状态").frame(width: 160, alignment: .leading)
                Text("最近活动").frame(width: 115, alignment: .trailing)
            }
            .font(.caption.weight(.medium)).foregroundStyle(DashboardPalette.secondaryInk)
            .padding(.vertical, 13)
            ForEach(visible) { task in
                let expanded = expandedTaskID == task.id
                FlatDivider()
                Button { expandedTaskID = expanded ? nil : task.id } label: {
                    HStack(spacing: 16) {
                        Label(task.project, systemImage: "folder.fill")
                            .lineLimit(1).truncationMode(.middle).help("\(task.project)\n\(task.id)")
                            .frame(width: 180, alignment: .leading)
                        HStack(spacing: 7) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
                                .frame(width: 10)
                            Text(task.conversationTitle ?? "暂无标题")
                                .lineLimit(1).truncationMode(.tail)
                                .foregroundStyle(task.conversationTitle == nil ? DashboardPalette.secondaryInk : DashboardPalette.ink)
                        }
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        HStack(spacing: 6) {
                            Circle().fill(statusColor(for: task, at: now)).frame(width: 7, height: 7)
                            Text(task.stalled(at: now) ? "疑似卡住" : task.phase.rawValue)
                            if task.repeatedError { Text("重复报错").font(.caption) }
                        }
                        .foregroundStyle(DashboardPalette.ink)
                        .frame(width: 160, alignment: .leading)
                        Text(task.lastActivity, style: .relative)
                            .monospacedDigit().foregroundStyle(DashboardPalette.secondaryInk)
                            .frame(width: 115, alignment: .trailing)
                            .help(task.lastActivity.formatted(date: .abbreviated, time: .standard))
                    }
                    .font(.callout).padding(.vertical, 9)
                }
                .buttonStyle(DashboardRowStyle())
                .help([task.project, task.conversationTitle, task.id, task.lastActivity.formatted(date: .abbreviated, time: .standard)]
                    .compactMap { $0 }.joined(separator: "\n"))
                .accessibilityHint(expanded ? "收起会话详情" : "展开会话详情")
                .accessibilityValue(expanded ? "已展开" : "已收起")
                if expanded {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(task.conversationTitle ?? "暂无标题").font(.callout.weight(.medium))
                        Text("会话 ID　\(task.id)").font(.caption.monospaced())
                            .foregroundStyle(DashboardPalette.secondaryInk)
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(DashboardPalette.canvas, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.bottom, 12)
                }
            }
        }
        .padding(.horizontal, 18).dashboardSurface()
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
