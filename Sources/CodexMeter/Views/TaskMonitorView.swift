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
        VStack(alignment: .leading, spacing: compact ? 6 : 14) {
            HStack {
                Text("任务监控").font(compact ? .callout.weight(.semibold) : .title2.bold())
                Spacer()
                if let openDetails {
                    Button("查看全部", action: openDetails).buttonStyle(.link)
                }
            }
            if store.context == nil {
                Text("请先选择 Codex 数据目录。").foregroundStyle(.secondary)
            } else if loadedContext != store.context?.id {
                Text("正在读取近期任务…").foregroundStyle(.secondary)
            } else if error {
                Text("暂时无法读取任务记录").foregroundStyle(.secondary)
            } else if current.isEmpty {
                Text("近两天暂无任务记录").foregroundStyle(.secondary)
            } else {
                Text("\(active) 个进行中 · \(warnings) 个异常")
                    .foregroundStyle(warnings > 0 ? Color.orange : Color.secondary)
                ForEach(compact ? Array(current.prefix(2)) : current) { task in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor(for: task, at: now))
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(task.project).lineLimit(1)
                            .help(task.id)
                        Spacer(minLength: 4)
                        if task.repeatedError { Text("重复报错").foregroundStyle(.orange) }
                        Text(task.stalled(at: now) ? "疑似卡住" : task.phase.rawValue)
                            .foregroundStyle(task.priority(at: now) == 0 ? Color.orange : Color.secondary)
                        if !compact {
                            Text(task.lastActivity, style: .relative)
                                .monospacedDigit().foregroundStyle(.secondary)
                                .accessibilityLabel("最近活动")
                        }
                    }
                    if !compact { Divider() }
                }
            }
            if !compact {
                Text("每 5 秒刷新。运行中连续 10 分钟无活动时提示疑似卡住，同一轮出现 3 次同类错误时提示重复报错。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(compact ? .caption : .callout)
        .task(id: isVisible ? store.context?.id : nil) {
            guard isVisible, let context = store.context else { return }
            while !Task.isCancelled {
                do {
                    let results = try await TaskMonitorReader.shared.read(source: context.source)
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

    private func statusColor(for task: MonitoredTask, at now: Date) -> Color {
        if task.repeatedError || task.stalled(at: now) { return .red }
        switch task.phase {
        case .running, .tool: return .green
        case .waiting: return .yellow
        case .failed: return .red
        case .completed, .stopped: return .gray
        }
    }

}
