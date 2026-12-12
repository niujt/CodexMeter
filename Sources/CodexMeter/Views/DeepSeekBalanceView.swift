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
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                if let accountName {
                    APIAccountHeading(name: accountName, provider: "DeepSeek · 当前余额",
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
                Button("刷新余额", systemImage: "arrow.clockwise") {
                    onActivate?()
                    Task { await balance.refresh(force: true) }
                }.disabled(!balance.hasCredential || balance.isRefreshing)
            }
            if balance.isRefreshing { ProgressView("正在查询 DeepSeek 余额…").controlSize(.small) }
            if let error = balance.errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Label(error, systemImage: "exclamationmark.triangle")
                    if balance.snapshot != nil { Text("以下为上次成功查询的结果，请留意查询时间。") }
                }.font(.callout)
            }

            if let snapshot = balance.snapshot {
                Label((balance.errorMessage == nil ? "" : "上次查询：")
                      + (snapshot.isAvailable ? "余额可供 API 调用" : "无可用余额供 API 调用"),
                      systemImage: snapshot.isAvailable ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                ForEach(snapshot.balances) { item in
                    DashboardPanel {
                        VStack(alignment: .leading, spacing: 20) {
                            Text(item.currencyTitle).font(.headline)
                            HStack(alignment: .top, spacing: 24) {
                                SummaryMetric(title: "剩余可用余额", value: money(item.total, currency: item.currency), detail: "充值余额 + 未过期赠金")
                                Spacer()
                                SummaryMetric(title: "充值余额", value: money(item.toppedUp, currency: item.currency), detail: "当前账户剩余充值金额")
                                Spacer()
                                SummaryMetric(title: "未过期赠金", value: money(item.granted, currency: item.currency), detail: "当前仍可使用的赠金")
                            }
                        }
                    }
                }
                if snapshot.balances.isEmpty {
                    Text("官方接口未返回余额明细，请稍后刷新或到官方控制台核对。")
                        .foregroundStyle(DashboardPalette.secondaryInk)
                }
                Text("查询时间：\(snapshot.checkedAt.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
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
                DashboardCard {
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
