import SwiftUI

enum AppIconStyle: String, CaseIterable, Identifiable {
    case flat, glass
    static let preferenceKey = "codexMeter.appIconStyle"
    var id: String { rawValue }
    var title: String { self == .flat ? "N 品牌（默认）" : "玻璃 · 黑白" }

    func assetName(for colorScheme: ColorScheme) -> String {
        switch (self, colorScheme) {
        case (.flat, .light): "FlatAppIconLight"
        case (.flat, .dark): "FlatAppIcon"
        case (.glass, .light): "GlassAppIcon"
        case (.glass, .dark): "GlassAppIconDark"
        @unknown default: self == .glass ? "GlassAppIcon" : "FlatAppIconLight"
        }
    }

    @MainActor private static var appliedAssetName: String?

    static func selected(defaults: UserDefaults = .standard) -> AppIconStyle {
        AppIconStyle(rawValue: defaults.string(forKey: preferenceKey) ?? "") ?? .flat
    }

    @MainActor static func applyDockIcon(defaults: UserDefaults = .standard) {
        let style = selected(defaults: defaults)
        if defaults.string(forKey: preferenceKey) == "original" {
            defaults.set(AppIconStyle.flat.rawValue, forKey: preferenceKey)
        }
        let appearance = AppAppearance(rawValue: defaults.string(forKey: AppAppearance.preferenceKey) ?? "") ?? .system
        let assetName = style.assetName(for: appearance.resolvedColorScheme(for: NSApp.effectiveAppearance))
        guard assetName != appliedAssetName else { return }
        guard let image = NSImage(named: assetName) else { return }
        NSApp.applicationIconImage = image
        appliedAssetName = assetName
    }
}

@MainActor
private struct SettingsLogo: View {
    let assetName: String
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale

    private static let thumbnails = NSCache<NSString, CGImage>()

    var body: some View {
        let scale = max(2, displayScale)
        let pixels = Int((size * scale).rounded(.up))
        let image = Self.thumbnail(named: assetName, pixels: pixels)
            .map { Image(decorative: $0, scale: scale) } ?? Image(systemName: "waveform.path.ecg.rectangle.fill")
        image.resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
    }

    private static func thumbnail(named name: String, pixels: Int) -> CGImage? {
        let key = "\(name):\(pixels)" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        guard let source = NSImage(named: name)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        // Prefilter the square asset before SwiftUI lays it out in points.
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let image = context.makeImage() else { return nil }
        thumbnails.setObject(image, forKey: key)
        return image
    }
}

@MainActor
struct SettingsView: View {
    static let selectedTabKey = "codexMeter.settings.selectedTab"
    let store: UsageStore
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("codexMeter.lowRateThreshold") private var lowRateThreshold = 20
    @AppStorage("codexMeter.deduplicateAlerts") private var deduplicateAlerts = true
    @AppStorage(RefreshPolicy.intervalKey) private var refreshInterval = RefreshPolicy.lowPowerDefault
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(AppIconStyle.preferenceKey) private var iconStyle = AppIconStyle.flat.rawValue
    @AppStorage(MenuBarQuotaDisplay.showPercentageKey) private var showMenuBarPercentage = false
    @AppStorage(SettingsView.selectedTabKey) private var selectedTab = "general"

    private var appearanceMode: AppAppearance {
        AppAppearance(rawValue: appearance) ?? .system
    }

    private var selectedIcon: AppIconStyle {
        AppIconStyle(rawValue: iconStyle) ?? .flat
    }

    private static let sections = [
        (id: "general", title: "通用", icon: "gearshape"),
        (id: "notifications", title: "提醒", icon: "bell.badge"),
        (id: "api", title: "API 账户", icon: "key"),
        (id: "about", title: "关于", icon: "info.circle")
    ]
    var accounts = APIAccountStore.shared

    var body: some View {
        let section = Self.sections.first { $0.id == selectedTab } ?? Self.sections[0]
        HStack(spacing: 0) {
            VStack(spacing: 7) {
                ForEach(Self.sections, id: \.id) { item in
                    let selected = item.id == section.id
                    Button { selectedTab = item.id } label: {
                        VStack(spacing: 5) {
                            Image(systemName: item.icon)
                                .font(.system(size: 16, weight: selected ? .semibold : .medium))
                                .frame(height: 19)
                            Text(item.title).font(.caption.weight(selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? DashboardPalette.accent : DashboardPalette.secondaryInk)
                        .frame(width: 68, height: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DashboardNavigationButtonStyle(selected: selected))
                    .help(item.title).accessibilityLabel(item.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.top, 17).frame(width: 88)
            .background(DashboardPalette.surface)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(section.title).font(.system(size: 22, weight: .bold))
                    .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)
                pane(section.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DashboardPalette.canvas)
        }
        .frame(width: 622, height: 516)
        .foregroundStyle(DashboardPalette.ink)
        .tint(DashboardPalette.accent)
        .preferredColorScheme(appearanceMode.colorScheme)
        .onAppear {
            if AppIconStyle(rawValue: iconStyle) == nil { iconStyle = AppIconStyle.flat.rawValue }
        }
        .onChange(of: iconStyle) { _, _ in AppIconStyle.applyDockIcon() }
        .onChange(of: appearance) { _, _ in AppIconStyle.applyDockIcon() }
    }

    @ViewBuilder private func pane(_ id: String) -> some View {
        switch id {
        case "notifications":
            Form {
                Section("低额度提醒") {
                    Picker("提醒阈值", selection: $lowRateThreshold) {
                        Text("剩余 5% 以下").tag(5)
                        Text("剩余 10% 以下").tag(10)
                        Text("剩余 20% 以下").tag(20)
                        Text("剩余 30% 以下").tag(30)
                        Text("剩余 50% 以下").tag(50)
                    }
                    Toggle("同日提醒去重", isOn: $deduplicateAlerts)
                    Text("同时会在预测到额度可能于重置前耗尽时提示。")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                }
                PermissionSettingsSection()
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        case "api":
            APISettingsView(accounts: accounts)
        case "about":
            VStack(spacing: 10) {
                SettingsLogo(assetName: selectedIcon.assetName(for: colorScheme), size: 64)
                Text("Codex Health").font(.title2.weight(.bold))
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                Text("版本 \(version)" + (build.map { "（构建 \($0)）" } ?? "") + " · 在本机统计 Codex 用量")
                    .foregroundStyle(DashboardPalette.secondaryInk)
                AppUpdateSection()
                    .padding(.top, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            Form {
                Section {
                    LabeledContent("额度来源") { QuotaSourcePicker(store: store) }
                }
                Section("本地数据") {
                    LabeledContent("Codex 数据目录") {
                        Text(store.selectedCodexPath.isEmpty ? "尚未授权" : store.selectedCodexPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(store.selectedCodexPath)
                            .textSelection(.enabled)
                            .foregroundStyle(DashboardPalette.secondaryInk)
                    }
                    LabeledContent("数据来源", value: store.dataSourceDescription)
                    Text(store.accountStatus).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    Button("重新选择 Codex 数据目录…", systemImage: "folder") {
                        store.chooseCodexFolder()
                    }
                    Text("Token 按目录统计，额度按登录账户隔离。切换账户后等待新采样，会话正文不会上传。")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                }

                Section("菜单栏与桌面") {
                    Toggle("显示额度百分比", isOn: $showMenuBarPercentage)
                    Text("实线越长，剩余额度越多。虚线表示上次采样，三点表示暂无有效额度。")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    FloatingSummaryButton(store: store)
                        .help("临时显示可拖动的用量摘要，关闭后可以从菜单栏重新打开")
                }

                Section("刷新") {
                    Picker("自动刷新", selection: $refreshInterval) {
                        Text("每 5 分钟").tag(300.0)
                        Text("每 15 分钟").tag(900.0)
                        Text("每 30 分钟").tag(1_800.0)
                    }
                    Text("前台按所选间隔刷新。界面隐藏或被遮挡时由系统调度，间隔至少 15 分钟，低电量时至少 30 分钟。温度较高时继续降频。打开摘要或手动刷新会按需检查并复用缓存。")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                }

                Section("外观") {
                    Picker("显示模式", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { mode in
                            Label(mode.title, systemImage: mode.icon).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    HStack(spacing: 12) {
                        SettingsLogo(assetName: selectedIcon.assetName(for: colorScheme), size: 44)
                            .accessibilityLabel(selectedIcon.title)
                        Picker("应用 Logo", selection: $iconStyle) {
                            ForEach(AppIconStyle.allCases) { style in
                                Text(style.title).tag(style.rawValue)
                            }
                        }
                    }
                    Text("N 品牌与玻璃样式均随显示模式切换浅色和深色配色。Dock 与应用内 Logo 同步更新，无需重启。")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }
}
