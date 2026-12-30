import SwiftUI

enum ModelRanking: String, CaseIterable {
    case tokens = "Token 用量"
    case requests = "有效轮次"
    case duration = "平均轮次耗时"
    case cache = "缓存命中率"

    func ordered(_ models: [ModelUsage]) -> [ModelUsage] {
        models.sorted { lhs, rhs in
            switch self {
            case .tokens: return lhs.tokens > rhs.tokens
            case .requests: return lhs.requests > rhs.requests
            case .duration: return (lhs.averageTurnSeconds ?? -1) > (rhs.averageTurnSeconds ?? -1)
            case .cache: return (lhs.cacheHitRate ?? -1) > (rhs.cacheHitRate ?? -1)
            }
        }
    }
}

struct ModelEfficiencyView: View {
    let store: UsageStore
    @State private var ranking = ModelRanking.tokens
    private var total: Int { store.snapshot.topModels.reduce(0) { $0 + $1.tokens } }

    private func column(_ key: ModelRanking, width: CGFloat) -> some View {
        Button { ranking = key } label: {
            HStack(spacing: 4) {
                Text(key == .tokens ? "Token" : key.rawValue)
                if key == ranking { Image(systemName: "arrow.down").font(.caption2.bold()) }
            }
            .foregroundStyle(key == ranking ? DashboardPalette.accent : DashboardPalette.secondaryInk)
            .frame(width: width, height: 26, alignment: .trailing)
        }
        .buttonStyle(DashboardRowStyle())
        .help("按\(key.rawValue)从高到低排序")
        .accessibilityAddTraits(key == ranking ? .isSelected : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                PageHeader(title: "模型与效率", subtitle: "近 7 天 · 仅统计能配对的用户消息与最终回答，耗时包含完整轮次。", store: store)
                Spacer()
                if store.snapshot.topModels.count > 1 {
                    Picker("排序", selection: $ranking) {
                        ForEach(ModelRanking.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }
                    .fixedSize().help("从高到低排序，样本不足的模型排在最后")
                }
            }
            if store.snapshot.topModels.isEmpty {
                ContentUnavailableView("暂无模型样本", systemImage: "cpu")
                    .frame(maxWidth: .infinity, minHeight: 420)
            } else {
                DashboardPanel {
                    HStack(spacing: 24) {
                        MetricRow("模型数", "\(store.snapshot.topModels.count)")
                        Divider().frame(height: 34)
                        MetricRow("合计 Token", UsageFormatters.tokens(total))
                        Divider().frame(height: 34)
                        MetricRow("有效轮次", store.snapshot.topModels.reduce(0) { $0 + $1.requests }.formatted())
                    }
                }
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Text("模型").frame(maxWidth: .infinity, alignment: .leading)
                        column(.tokens, width: 88)
                        Text("用量占比").frame(width: 150, alignment: .leading)
                        column(.requests, width: 74)
                        column(.duration, width: 112)
                        column(.cache, width: 104)
                            .help("缓存命中率 = 缓存输入 / 全部输入。缓存仍消耗 Token，不能等额换算为订阅额度。")
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(DashboardPalette.secondaryInk)
                    .padding(.vertical, 8)
                    ForEach(ranking.ordered(store.snapshot.topModels), id: \.name) { model in
                        FlatDivider()
                        HStack(spacing: 12) {
                            Text(model.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(model.name)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(UsageFormatters.tokens(model.tokens)).frame(width: 88, alignment: .trailing)
                            HStack(spacing: 6) {
                                ProgressView(value: Double(model.tokens), total: Double(max(1, total)))
                                    .accessibilityLabel("Token 用量占比")
                                Text(UsageFormatters.percentage(Double(model.tokens) / Double(max(1, total))))
                                    .font(.caption).frame(width: 48, alignment: .trailing)
                            }
                            .frame(width: 150)
                            Text(model.requests.formatted()).frame(width: 74, alignment: .trailing)
                            Text(model.averageTurnSeconds.map { UsageFormatters.turnDuration(seconds: $0) } ?? "样本不足")
                                .frame(width: 112, alignment: .trailing)
                            Text(model.cacheHitRate.map(UsageFormatters.percentage) ?? "样本不足")
                                .frame(width: 104, alignment: .trailing)
                        }
                        .monospacedDigit().font(.callout).padding(.vertical, 15)
                    }
                }
                .padding(.horizontal, 18).dashboardSurface()
                Label("缓存命中率按缓存输入占全部输入的比例计算，缓存输入仍计入 Token。", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
        }
        .padding(28).frame(maxWidth: 1_100, alignment: .leading)
    }
}
