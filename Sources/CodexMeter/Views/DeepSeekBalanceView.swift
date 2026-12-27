import AppKit
import SwiftUI

@MainActor
struct DeepSeekBalanceView: View {
    let balance: DeepSeekBalanceStore
    var accountName: String? = nil
    var onActivate: (() -> Void)? = nil
    var isActive = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                if let accountName {
                    APIAccountHeading(name: accountName, provider: "DeepSeek · 账户余额",
                                      isActive: isActive, onActivate: onActivate)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("DeepSeek 余额").font(.title2.weight(.semibold))
                        Text("DeepSeek 官方账户 · 当前剩余余额")
                            .font(.subheadline).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                    Spacer()
                    Button("设置密钥", systemImage: "key") { openDeepSeekSettings() }
                }
                Button(isActive || onActivate == nil ? "刷新余额" : "刷新并显示", systemImage: "arrow.clockwise") {
                    onActivate?()
                    Task { await balance.refresh(force: true) }
                }
                .disabled(!balance.hasCredential || balance.isRefreshing)
                .help(isActive || onActivate == nil ? "刷新余额" : "立即查询并在菜单栏显示此账户")
            }
            if balance.isRefreshing { ProgressView("正在查询 DeepSeek 余额…").controlSize(.small) }
            if let error = balance.errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(DashboardPalette.quotaColor(.red))
                    if balance.snapshot != nil { Text("以下为上次成功查询的结果，请留意查询时间。") }
                }.font(.callout)
            }

            if let snapshot = balance.snapshot {
                let current = balance.errorMessage == nil
                StatusTip(text: (current ? "" : "上次查询 · ")
                      + (snapshot.isAvailable ? "余额可供 API 调用" : "无可用余额供 API 调用"),
                      icon: current && snapshot.isAvailable ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
                      color: DashboardPalette.quotaColor(current && snapshot.isAvailable ? .green : .yellow))
                ForEach(snapshot.balances) { item in
                    DashboardPanel {
                        VStack(alignment: .leading, spacing: 20) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("剩余可用余额").font(.headline)
                                Spacer()
                                Text(item.currencyTitle).font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                            }
                            Text(money(item.total, currency: item.currency))
                                .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                            FlatDivider()
                            HStack(spacing: 24) {
                                MetricRow("充值余额", money(item.toppedUp, currency: item.currency))
                                Divider().frame(height: 34)
                                MetricRow("未过期赠金", money(item.granted, currency: item.currency))
                            }
                        }
                    }
                }
                if snapshot.balances.isEmpty {
                    Text("官方接口未返回余额明细，请稍后刷新或到官方控制台核对。")
                        .foregroundStyle(DashboardPalette.secondaryInk)
                }
                Label("上次成功查询 · \(snapshot.checkedAt.formatted(date: .abbreviated, time: .standard))",
                      systemImage: "clock")
                    .font(.callout).foregroundStyle(current ? DashboardPalette.secondaryInk : DashboardPalette.quotaColor(.yellow))
            } else if accountName != nil && !balance.hasCredential && balance.errorMessage == nil {
                Label("未配置 DeepSeek API Key", systemImage: "key").font(.callout)
            } else if accountName == nil && !balance.hasCredential {
                ContentUnavailableView {
                    Label("连接 DeepSeek", systemImage: "key")
                } description: {
                    Text("在设置的“API → DeepSeek”中配置 DeepSeek API Key，查看账户剩余余额。")
                } actions: {
                    Button("配置 DeepSeek 密钥") { openDeepSeekSettings() }
                }.frame(minHeight: 230)
            }

            if accountName == nil {
                DashboardPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("余额说明").font(.headline)
                        Text("余额由 DeepSeek 官方实时查询接口返回，属于所配置密钥对应的账户。人民币与美元分别展示，不合并换算。")
                        Text("进入页面时查询，5 分钟内复用当前结果；手动刷新立即查询。密钥与 OpenAI 分开保存在本机钥匙串。")
                        Link("打开 DeepSeek 控制台", destination: URL(string: "https://platform.deepseek.com/")!)
                    }.font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                }
            }
        }
        .padding(accountName == nil ? 28 : 0)
        .frame(maxWidth: 1_100, alignment: .leading)
        .task { await balance.refresh() }
        .onChange(of: balance.credentialRevision) { _, _ in Task { await balance.refresh() } }
    }

    private func openDeepSeekSettings() {
        UserDefaults.standard.set("deepseek", forKey: APISettingsView.providerKey)
        UserDefaults.standard.set("api", forKey: SettingsView.selectedTabKey)
        openSettings()
    }

    private func money(_ amount: Decimal, currency: String) -> String {
        amount.formatted(.currency(code: currency).precision(.fractionLength(2...8)))
    }
}
