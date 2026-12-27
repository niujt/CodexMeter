import SwiftUI

struct ResetHistoryView: View {
    let store: UsageStore
    private let previewCount = 2
    @State private var showsAllEvents = false

    private var history: ResetHistoryStore { store.resetHistory }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("额度重置卡记录", systemImage: "clock.arrow.circlepath").font(.headline)
                if let balance = history.balance {
                    Text("剩余 \(balance.availableCount) 张")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                    if balance.availableCount > 0 {
                        expirationLabel(balance)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(DashboardPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if store.context?.quotaScope != nil {
                    Text(history.isLoading ? "查询余额中…" : "余额暂不可用")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                }
                Spacer()
                Button(history.isLoading ? "读取中…" : "刷新记录") {
                    Task { await refresh(force: true) }
                }
                .disabled(history.isLoading || store.context?.quotaScope == nil)
            }
            Text("重置卡可用于主动重置额度。仅凭额度周期中的「提前重置」，无法判断是否使用了重置卡。")
                .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if history.isLoading {
                ProgressView(history.hasLoaded ? "正在同步重置卡信息…" : "正在读取重置卡记录…").controlSize(.small)
            } else if let error = history.error {
                Text(error).font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
            } else if history.hasLoaded && history.events.isEmpty {
                Text("暂无获得或使用重置卡的记录。")
                    .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
            } else if !history.hasLoaded {
                Text(store.context?.quotaScope == nil ? store.accountStatus : "当前账户的重置卡记录会自动同步并保存在本地。同步不会消耗重置卡。")
                    .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
            }
            if let warning = history.persistenceWarning {
                Text(warning).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
            if let checkedAt = history.loadedAt {
                Text("\(history.hasSavedHistory ? "本地已保存" : "当前已读取") \(history.events.count) 条 · 最近同步 \(checkedAt.formatted(.dateTime.month().day().hour().minute()))")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
            ForEach(Array(history.events.prefix(showsAllEvents ? history.events.count : previewCount))) { event in
                HStack {
                    Text(event.title).font(.callout)
                    Spacer()
                    Text(event.occurredAt.formatted(.dateTime.year().month().day().hour().minute().timeZone()))
                        .font(.callout.monospacedDigit()).foregroundStyle(DashboardPalette.secondaryInk)
                }
                .padding(.vertical, 5)
                FlatDivider()
            }
            if history.events.count > previewCount {
                Button(showsAllEvents ? "收起" : "更多（剩余 \(history.events.count - previewCount) 条）") {
                    showsAllEvents.toggle()
                }.buttonStyle(.borderless).help("展开或收起重置卡历史记录")
            }
        }
        .task(id: store.context?.id) {
            showsAllEvents = false
            await refresh()
        }
    }

    private func expirationLabel(_ balance: ResetCardBalance) -> Text {
        guard let date = balance.nextExpiration else { return Text("到期时间未知") }
        let stamp = date.formatted(.dateTime.year().month().day().hour().minute().timeZone())
        return balance.availableCount == 1 ? Text("\(stamp) 到期") : Text("最早于 \(stamp) 到期")
    }

    @MainActor
    private func refresh(force: Bool = false) async {
        store.synchronizeContext()
        await history.refresh(context: store.context, force: force)
        if force { showsAllEvents = false }
    }
}
