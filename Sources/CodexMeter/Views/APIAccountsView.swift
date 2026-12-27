import SwiftUI

/// Dashboard and menu use the same dated result. Rendering never activates a binding.
@MainActor
struct APIAccountSummary {
    let metric: String
    let value: String?
    let note: String?
    let checkedAt: Date?

    init(session: APIAccountSession, now: Date = .now) {
        switch session {
        case .openAI(let store):
            if let budget = store.budget {
                metric = "本周期 · UTC"
                let cycle = store.currentCycle(at: now)
                var lines = [String]()
                if let usage = budget.usage(for: cycle) {
                    lines.append(budget.summary(usage))
                } else if cycle?.previousCycleCosts != nil {
                    lines.append("预计剩余暂不可用")
                }
                if let usage = cycle?.usage.value {
                    lines.append((Decimal(usage.input) + Decimal(usage.output)).formatted() + " Token")
                }
                value = lines.isEmpty ? nil : (lines + [budget.resetText(at: now)]).joined(separator: "\n")
                note = store.errorMessage ?? cycle?.warnings.first
                checkedAt = cycle?.checkedAt
                return
            }
            metric = "本月用量"
            let current = store.snapshot.flatMap { $0.periodStart == APIBillingSnapshot.monthStart(at: now) ? $0 : nil }
            let tokens = current?.usage.value.map { (Decimal($0.input) + Decimal($0.output)).formatted() + " Token" }
            let costs = current?.costs.value.map { costs in
                let amounts = costs.amounts.isEmpty ? ["usd": Decimal.zero] : costs.amounts
                return amounts.sorted { $0.key < $1.key }.map {
                    $0.value.formatted(.currency(code: $0.key.uppercased()))
                }.joined(separator: " / ")
            }
            let fields = [tokens, costs].compactMap { $0 }
            value = fields.isEmpty ? nil : fields.joined(separator: " · ")
            note = store.errorMessage ?? current?.warnings.first
            checkedAt = current?.checkedAt
        case .deepSeek(let store):
            metric = "可用余额"
            let balances = store.snapshot?.balances ?? []
            value = balances.isEmpty ? nil : balances.map {
                $0.total.formatted(.currency(code: $0.currency).precision(.fractionLength(2...8)))
            }.joined(separator: " / ")
            note = store.errorMessage ?? (store.snapshot?.isAvailable == false ? "余额不足以调用 API" : nil)
            checkedAt = store.snapshot?.checkedAt
        }
    }
}

struct APIAccountRow: View {
    let account: APIAccount
    let session: APIAccountSession
    var compact = false
    @State private var expanded = false

    var body: some View {
        let summary = APIAccountSummary(session: session)
        let title = account.provider.title + " · " + account.name
        let stamp = summary.checkedAt.map { $0.formatted(date: .abbreviated, time: .shortened) }
        let placeholder = session.isRefreshing ? "查询中…" : summary.note == nil ? "暂无数据" : "查询未完成"
        if compact {
            let value = summary.value ?? placeholder
            let headline = value.components(separatedBy: "\n").first ?? value
            Button { expanded.toggle() } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(account.provider.title).fontWeight(.medium)
                        if account.name != "默认账户" {
                            Text(account.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        if summary.note != nil {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                        }
                        Text(headline).monospacedDigit().lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(headline.hasPrefix("超额") ? DashboardPalette.quotaColor(.red) : DashboardPalette.ink)
                            .layoutPriority(1)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }
                    if expanded {
                        Text([title, summary.metric, stamp].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                        Text(value).monospacedDigit()
                        if let note = summary.note { Text(note).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }
                .font(.callout).frame(minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .accessibilityHint(expanded ? "收起账户详情" : "展开查看明细与查询时间")
            .help([title, summary.metric, value, stamp, summary.note].compactMap { $0 }.joined(separator: "\n"))
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    Text([summary.metric, stamp].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                if summary.note != nil {
                    Image(systemName: "exclamationmark.circle").accessibilityLabel("数据有提示")
                }
                Text(summary.value ?? placeholder)
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            .help([title, summary.metric, stamp, summary.note].compactMap { $0 }.joined(separator: "\n"))
        }
    }
}

struct APIMenuSummary: View {
    let accounts: APIAccountStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = accounts.loadError {
                Text(error.localizedDescription).font(.caption)
            }
            if accounts.menuAccounts.isEmpty && accounts.loadError == nil {
                Text("可在设置中绑定 API 账户").font(.caption).foregroundStyle(DashboardPalette.popoverSecondaryInk)
            }
            ForEach(accounts.menuAccounts) { account in
                if let session = accounts.sessions[account.id] {
                    APIAccountRow(account: account, session: session, compact: true)
                }
            }
        }
    }
}

struct APIOverview: View {
    let accounts: APIAccountStore
    let showDetails: (UUID) -> Void

    var body: some View {
        VStack {
            if !accounts.accounts.isEmpty {
                DashboardPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("API 账户").font(.headline)
                            Spacer()
                            Text("查看后，菜单栏将显示该服务商的这个账户")
                                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        ForEach(accounts.accounts) { account in
                            if let session = accounts.sessions[account.id] {
                                Divider()
                                Button {
                                    accounts.activate(account.id)
                                    showDetails(account.id)
                                } label: {
                                    HStack {
                                        APIAccountRow(account: account, session: session)
                                        if accounts.menuAccounts.contains(where: { $0.id == account.id }) {
                                            Image(systemName: "menubar.rectangle").foregroundStyle(.secondary)
                                                .accessibilityLabel("菜单栏显示中")
                                        }
                                        Image(systemName: "chevron.right").font(.caption)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("查看详情并在菜单栏显示此账户")
                                .task(id: session.identity) { await session.refresh(force: false) }
                            }
                        }
                    }
                }
            }
        }
        .task { accounts.prepare() }
    }
}

struct APIAccountsView: View {
    var accounts = APIAccountStore.shared
    var provider: APIKeychain.Provider? = nil
    var focusedAccount: UUID? = nil
    @Environment(\.openSettings) private var openSettings

    private var rows: [APIAccount] {
        accounts.accounts.filter { provider == nil || $0.provider == provider }.sorted {
            $0.id == focusedAccount && $1.id != focusedAccount
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                DashboardTitle(title: provider == .deepSeek ? "DeepSeek 余额" : "API 用量与费用",
                               subtitle: "单独刷新会切换菜单栏账户。工具栏批量刷新保留当前选择。")
                Spacer()
                Button("管理账户", systemImage: "key") {
                    UserDefaults.standard.set("api", forKey: SettingsView.selectedTabKey)
                    let selected = provider ?? rows.first?.provider ?? .openAI
                    UserDefaults.standard.set(selected.rawValue, forKey: APISettingsView.providerKey)
                    openSettings()
                }
            }
            if let error = accounts.loadError {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(DashboardPalette.quotaColor(.red))
            }
            if rows.isEmpty && accounts.loadError == nil {
                ContentUnavailableView("尚未绑定 API 账户", systemImage: "key",
                    description: Text("在“设置 → API 账户”中添加账户，查看用量、费用或余额。"))
            }
            ForEach(rows) { account in
                if let session = accounts.sessions[account.id] {
                    detail(account, session: session).id(session.identity)
                }
            }
            if !rows.isEmpty {
                HStack(spacing: 16) {
                    if rows.contains(where: { $0.provider == .openAI }) {
                        Link("OpenAI 账单", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!)
                        Link("OpenAI 用量", destination: URL(string: "https://platform.openai.com/usage")!)
                    }
                    if rows.contains(where: { $0.provider == .deepSeek }) {
                        Link("DeepSeek 控制台", destination: URL(string: "https://platform.deepseek.com/")!)
                    }
                }.font(.callout).underline()
            }
            if rows.contains(where: { $0.provider == .openAI }) {
                Text("OpenAI 费用按组织统计，文本用量仅包含受支持的模型请求。相同组织的多个密钥可能显示同一份账单。")
                    .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
            }
            if rows.contains(where: { $0.provider == .deepSeek }) {
                Text("DeepSeek 余额按币种分别展示，包含充值余额和未过期赠金。")
                    .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
            }
        }
        .padding(28)
        .frame(maxWidth: 1_100, alignment: .leading)
        .task { accounts.prepare() }
    }

    @ViewBuilder private func detail(_ account: APIAccount, session: APIAccountSession) -> some View {
        let active = accounts.menuAccounts.contains { $0.id == account.id }
        let activate: () -> Void = { accounts.activate(account.id) }
        switch session {
        case .openAI(let store):
            APIBillingView(billing: store, accountName: account.name, onActivate: activate, isActive: active)
        case .deepSeek(let store):
            DeepSeekBalanceView(balance: store, accountName: account.name, onActivate: activate, isActive: active)
        }
    }
}
