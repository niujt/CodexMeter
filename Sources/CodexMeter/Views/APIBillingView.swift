import AppKit
import SwiftUI

struct APIAccountHeading: View {
    let name: String
    let provider: String
    let isActive: Bool
    let onActivate: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(DashboardPalette.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.title3.weight(.semibold)).lineLimit(2).help(name)
                Text(provider).font(.subheadline).foregroundStyle(DashboardPalette.secondaryInk)
            }
            Spacer()
            if isActive {
                StatusTip(text: "菜单栏显示中", icon: "checkmark.circle.fill", color: DashboardPalette.quotaColor(.green))
            } else if let onActivate {
                Button("在菜单栏显示", systemImage: "menubar.rectangle", action: onActivate)
            }
        }
    }
}

/// Ordinary refresh leaves the menu selection alone. The split menu keeps the
/// explicit refresh-and-display shortcut for a secondary account.
struct APIRefreshButton: View {
    let title: String
    let activate: (() -> Void)?
    let refresh: () -> Void

    var body: some View {
        if let activate {
            Menu {
                Button("刷新并在菜单栏显示") {
                    activate()
                    refresh()
                }
            } label: {
                Label(title, systemImage: "arrow.clockwise")
            } primaryAction: {
                refresh()
            }
            .help("刷新当前账户，展开菜单可同时切换菜单栏显示")
        } else {
            Button(title, systemImage: "arrow.clockwise", action: refresh).help(title)
        }
    }
}

@MainActor
struct APIBillingView: View {
    let billing: APIBillingStore
    var accountName: String? = nil
    var onActivate: (() -> Void)? = nil
    var isActive = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                if let accountName {
                    APIAccountHeading(name: accountName, provider: "OpenAI · 用量与费用（UTC）",
                                      isActive: isActive, onActivate: onActivate)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("API 用量与费用").font(.title2.weight(.semibold))
                        Text("OpenAI 官方组织数据 · 按 UTC 统计")
                            .font(.subheadline).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                    Spacer()
                    Button("设置密钥", systemImage: "key") { openAPISettings() }
                }
                APIRefreshButton(title: "刷新 API", activate: isActive ? nil : onActivate) {
                    Task { await billing.refresh(force: true) }
                }
                .disabled(!billing.hasCredential || billing.isRefreshing)
            }

            if billing.isRefreshing { ProgressView("正在查询官方 API…").controlSize(.small) }
            if let error = billing.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(DashboardPalette.quotaColor(.red))
            }

            OpenAIBudgetPanel(billing: billing).id(ObjectIdentifier(billing))
            if let snapshot = billing.snapshot, snapshot.periodStart == APIBillingSnapshot.monthStart(at: .now) {
                summary(snapshot)
                if !snapshot.warnings.isEmpty {
                    DashboardPanel {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(snapshot.hasData ? "部分查询未完成" : "查询未完成", systemImage: "exclamationmark.triangle")
                                .font(.headline)
                            ForEach(snapshot.warnings, id: \.self) { warning in
                                Text(warning).font(.callout).textSelection(.enabled)
                            }
                        }
                    }
                }
                Text("自然月统计区间：\(utcDate(snapshot.periodStart)) 至 \(utcDate(snapshot.checkedAt)) UTC。费用与用量可能存在统计延迟。")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            } else if accountName != nil && !billing.hasCredential && billing.errorMessage == nil {
                Label("未配置 OpenAI Admin API Key", systemImage: "key").font(.callout)
            } else if accountName == nil && !billing.hasCredential {
                ContentUnavailableView {
                    Label("连接 OpenAI API", systemImage: "key")
                } description: {
                    Text("在设置的“API”页导入 Admin API Key，查看组织本月费用和用量。")
                } actions: {
                    Button("打开设置") { openAPISettings() }
                }.frame(minHeight: 230)
            }

            if accountName == nil {
                DashboardPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("统计范围").font(.headline)
                        Text("费用涵盖该密钥所属组织的全部项目与 API 消费。Token 与请求数来自官方文本用量接口，包含其支持的模型请求，不涵盖所有音频、图像或存储用量。")
                        Text("这里展示消费记录与组织月度预算；充值余额请在官方账单页查看。")
                        HStack {
                            Link("官方账单", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!)
                            Link("官方用量", destination: URL(string: "https://platform.openai.com/usage")!)
                        }
                    }.font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                }
            }
        }
        .padding(accountName == nil ? 28 : 0)
        .frame(maxWidth: 1_100, alignment: .leading)
        .task { await billing.refresh() }
        .onChange(of: billing.credentialRevision) { _, _ in Task { await billing.refresh() } }
    }

    @ViewBuilder private func summary(_ snapshot: APIBillingSnapshot) -> some View {
        DashboardPanel {
            HStack(alignment: .top, spacing: 24) {
                SummaryMetric(title: "本月消费", value: costText(snapshot.costs.value), detail: "组织全部 API 费用")
                Spacer()
                SummaryMetric(title: "月度消费上限", value: limitText(snapshot.spendLimit.value), detail: enforcementText(snapshot.spendLimit.value))
                Spacer()
                SummaryMetric(title: "预算剩余估算", value: snapshot.estimatedBudgetRemaining.map(money) ?? "—", detail: "上限减去已记录消费")
            }
        }
        DashboardPanel {
            VStack(alignment: .leading, spacing: 18) {
                Text("本月文本 API 用量").font(.headline)
                HStack(spacing: 24) {
                    MetricRow("输入 Token", snapshot.usage.value.map { $0.input.formatted() } ?? "—")
                    MetricRow("其中缓存输入", snapshot.usage.value.map { $0.cachedInput.formatted() } ?? "—")
                    MetricRow("输出 Token", snapshot.usage.value.map { $0.output.formatted() } ?? "—")
                    MetricRow("请求数", snapshot.usage.value.map { $0.requests.formatted() } ?? "—")
                }
                Text("缓存输入已包含在输入 Token 中。")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
        }
    }

    private func openAPISettings() {
        UserDefaults.standard.set("openai", forKey: APISettingsView.providerKey)
        UserDefaults.standard.set("api", forKey: SettingsView.selectedTabKey)
        openSettings()
    }

    private func costText(_ costs: APICosts?) -> String {
        guard let costs else { return "—" }
        if costs.amounts.isEmpty { return money(0) }
        return costs.amounts.keys.sorted().map { currency in
            costs.amounts[currency]!.formatted(.currency(code: currency.uppercased()))
        }.joined(separator: " / ")
    }

    private func money(_ amount: Decimal) -> String { amount.formatted(.currency(code: "USD")) }
    private func limitText(_ limit: APISpendLimitState?) -> String {
        switch limit {
        case .notConfigured: "未配置"
        case .configured(let amount, _): money(amount)
        case nil: "—"
        }
    }
    private func enforcementText(_ limit: APISpendLimitState?) -> String {
        switch limit {
        case .configured(_, true): "已启用硬限制"
        case .configured(_, false): "硬限制未生效"
        case .notConfigured: "组织未设置消费上限"
        case nil: "等待有效查询结果"
        }
    }
    private func utcDate(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute()
        style.timeZone = TimeZone(secondsFromGMT: 0)!
        return date.formatted(style)
    }
}

private struct OpenAIBudgetPanel: View {
    let billing: APIBillingStore
    @State private var day: Int
    @State private var amount: String

    init(billing: APIBillingStore) {
        self.billing = billing
        let plan = billing.budget ?? .standard
        _day = State(initialValue: plan.day)
        _amount = State(initialValue: NSDecimalNumber(decimal: plan.amount).stringValue)
    }

    private var draft: OpenAIBudget? {
        guard amount.wholeMatch(of: /[0-9]{1,9}(\.[0-9]{1,2})?/) != nil,
              let number = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")), number > 0 else { return nil }
        return OpenAIBudget(amount: number, day: day)
    }

    var body: some View {
        let now = Date.now
        let cycle = billing.currentCycle(at: now)
        let budgetUsage = billing.budget?.usage(for: cycle)
        DashboardPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("本地周期预算").font(.headline)
                    Spacer()
                    if let budget = billing.budget, let budgetUsage, budgetUsage.total > budget.amount {
                        StatusTip(text: "超出预算", icon: "exclamationmark.triangle.fill", color: DashboardPalette.quotaColor(.red))
                    }
                }
                HStack {
                    Text("预算 (USD)")
                    TextField("100", text: $amount).frame(width: 92).accessibilityLabel("月度预算（美元）")
                    Picker("每月重置日", selection: $day) {
                        ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) }
                    }.fixedSize()
                    Button("应用预算") {
                        guard let draft else { return }
                        billing.setBudget(draft)
                        Task { await billing.refresh() }
                    }.disabled(draft == nil || draft == billing.budget)
                }
                Text("仅用于本机估算，按 UTC 结算。不会更改服务商的组织月度上限。")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                if draft == nil { Text("请输入正数，最多两位小数。").foregroundStyle(DashboardPalette.quotaColor(.yellow)) }
                if let budget = billing.budget {
                    FlatDivider()
                    Text(budget.resetText(at: now) + " · UTC 00:00").font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                    if let budgetUsage {
                        Text(budget.summary(budgetUsage)).font(.title3.weight(.semibold)).monospacedDigit()
                        ProgressView(value: min(1, max(0, NSDecimalNumber(decimal: budgetUsage.total / budget.amount).doubleValue)))
                            .accessibilityLabel("本周期预算已使用比例")
                    } else if let spent = cycle?.costs.value?.usd {
                        Text("本期消费 \(spent.formatted(.currency(code: "USD"))) · 预计剩余暂不可用")
                    } else {
                        Text("周期消费和剩余额度暂不可用")
                    }
                    if let usage = cycle?.usage.value {
                        Text("本周期 \((Decimal(usage.input) + Decimal(usage.output)).formatted()) Token · \(usage.requests.formatted()) 次请求").monospacedDigit()
                    }
                    if let cycle {
                        ForEach(cycle.warnings, id: \.self) { Text($0).foregroundStyle(DashboardPalette.quotaColor(.yellow)) }
                        Text("统计自 " + cycle.periodStart.formatted(.iso8601.year().month().day()) + " UTC · 预计剩余扣除本期消费和上期超额，两期均按当前额度估算，实际余额以官网为准。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("按 UTC 零点重置，短月取当月最后一天。设置仅在本机生效。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
