import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct APISettingsView: View {
    static let providerKey = "codexMeter.settings.apiProvider"
    var accounts = APIAccountStore.shared
    @AppStorage(APISettingsView.providerKey) private var provider: APIKeychain.Provider = .openAI

    var body: some View {
        VStack(spacing: 0) {
            Picker("服务商", selection: $provider) {
                ForEach(APIKeychain.Provider.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20).padding(.top, 6)
            ProviderAccountForm(accounts: accounts, provider: provider)
                .id(provider) // Discard the previous provider's unsaved credentials.
        }
        .task { accounts.prepare() }
    }
}

@MainActor
private struct ProviderAccountForm: View {
    let accounts: APIAccountStore
    let provider: APIKeychain.Provider
    @State private var editing: APIAccount?
    @State private var pendingUnbind: APIAccount?
    @State private var viewedID: UUID?
    @State private var name = ""
    @State private var keyText = ""
    @State private var feedback: String?
    @State private var removalError: String?

    private var keyTitle: String {
        switch provider {
        case .openAI: "Admin API Key"
        case .deepSeek: "DeepSeek API Key"
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                if let error = accounts.loadError {
                    HStack {
                        Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("重试") { accounts.prepare() }
                    }
                }
                Section("已绑定账户") {
                    let bound = accounts.accounts.filter { $0.provider == provider }
                    if bound.isEmpty {
                        Text("尚未绑定 \(provider.title) 账户。").foregroundStyle(.secondary)
                    }
                    ForEach(bound) { account in
                        VStack(alignment: .leading, spacing: 5) {
                            accountRow(account) {
                                setEditor(account)
                                scroll.scrollTo("editor", anchor: .center)
                            }
                            if viewedID == account.id, let session = accounts.sessions[account.id] {
                                let summary = APIAccountSummary(session: session)
                                if let value = summary.value {
                                    Text(summary.metric + "  " + value).font(.callout).monospacedDigit()
                                }
                                if let date = summary.checkedAt {
                                    Text("上次查询 " + date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if let note = summary.note {
                                    Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(DashboardPalette.quotaColor(.yellow))
                                } else if summary.value == nil && !session.isRefreshing {
                                    Text("暂无数据，请检查此账户的密钥。").font(.caption)
                                }
                            }
                        }
                    }
                    if let removalError {
                        Label(removalError, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(DashboardPalette.quotaColor(.red))
                    }
                }
                editor.disabled(accounts.loadError != nil)
                guidance
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .onDisappear { setEditor(nil) }
        .alert(item: $pendingUnbind) { account in
            Alert(
                title: Text("解除 \(account.provider.title) 账户“\(account.name)”的绑定？"),
                message: Text("仅移除此 Mac 上的绑定记录和对应的钥匙串密钥。服务商账户不受影响，远端密钥仍然有效。"),
                primaryButton: .destructive(Text("解除绑定")) { unbind(account) },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private func accountRow(_ account: APIAccount, edit: @escaping () -> Void) -> some View {
        let active = accounts.menuAccounts.contains { $0.id == account.id }
        let refreshing = accounts.sessions[account.id]?.isRefreshing == true
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(account.name).lineLimit(2).help(account.name)
                if active {
                    Label("菜单栏显示中", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if refreshing { ProgressView().controlSize(.small) }
            APIRefreshButton(title: "查看", activate: active ? nil : { accounts.activate(account.id) }) {
                viewedID = account.id
                Task { await accounts.sessions[account.id]?.refresh(force: true) }
            }
            .disabled(refreshing)
            if !active {
                Button("在菜单栏显示", systemImage: "menubar.rectangle") { accounts.activate(account.id) }
                    .labelStyle(.iconOnly).help("在菜单栏显示此账户")
            }
            Button("编辑", action: edit)
            Button("解除绑定…", role: .destructive) { pendingUnbind = account }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var editor: some View {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let validName = (1...24).contains(label.count)
        return Section {
            TextField("账户名称", text: $name, prompt: Text("便于区分的名称，最多 24 个字符"))
                .id("editor")
            if !name.isEmpty && !validName {
                Text("请输入 1 到 24 个字符的账户名称。")
                    .font(.caption).foregroundStyle(DashboardPalette.quotaColor(.red))
            }
            SecureField(keyTitle, text: $keyText, prompt: Text(editing == nil ? "输入密钥" : "重新输入或导入密钥"))
                .autocorrectionDisabled()
            HStack {
                Button("从文件导入…", systemImage: "doc") { importKey() }
                Spacer()
                if editing != nil {
                    Button("取消编辑") { setEditor(nil) }
                }
                Button(editing == nil ? "添加绑定" : "替换绑定") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!validName || keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let feedback { Text(feedback).font(.callout) }
        } header: {
            if let editing {
                Text("正在编辑 \(provider.title) 账户“\(editing.name)”")
            } else {
                Text("添加 \(provider.title) 账户")
            }
        } footer: {
            Text("密钥保存在本机钥匙串。添加或替换密钥后，菜单栏会显示该账户。")
        }
    }

    private var guidance: some View {
        Section("查询权限与范围") {
            switch provider {
            case .openAI:
                Text("使用组织的 Admin API Key。查询费用与用量需要 api.usage.read，查询组织消费上限需要 api.management.read。")
                Link("创建 Admin API Key", destination: URL(string: "https://platform.openai.com/settings/organization/admin-keys")!)
                Link("查看充值余额", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!)
            case .deepSeek:
                Text("使用普通 DeepSeek API Key 查询总余额、充值余额和未过期赠金。查询不会调用模型。")
                Link("管理 DeepSeek API Key", destination: URL(string: "https://platform.deepseek.com/api_keys")!)
            }
        }
        .font(.callout)
    }

    private func setEditor(_ account: APIAccount?) {
        editing = account
        name = account?.name ?? ""
        keyText = ""
        feedback = nil
    }

    private func save() {
        do {
            let account = try accounts.bind(provider: provider, name: name,
                                            text: keyText, replacing: editing?.id)
            viewedID = nil
            setEditor(nil)
            feedback = "已绑定“\(account.name)”，可在仪表盘查看详情。"
        } catch {
            feedback = (error as? APIAccountError ?? .unavailable).localizedDescription
        }
    }

    private func unbind(_ account: APIAccount) {
        removalError = nil
        guard accounts.accounts.contains(account) else { return }
        do {
            try accounts.unbind(account.id)
            if editing?.id == account.id { setEditor(nil) }
            feedback = nil
        } catch {
            removalError = (error as? APIAccountError ?? .unavailable).localizedDescription
        }
    }

    private func importKey() {
        let panel = NSOpenPanel()
        panel.title = "导入 \(provider.title) 密钥"
        panel.message = "选择仅含一个 \(keyTitle) 的 UTF-8 文本文件。导入后请确认并保存绑定。"
        panel.allowedContentTypes = [.plainText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= 16_384 else { throw APIAccountError.invalidKey }
            let text = try String(contentsOf: url, encoding: .utf8)
            keyText = try APIKeychain.extract(from: text, provider: provider)
            feedback = "密钥已填入，尚未保存。"
        } catch {
            keyText = ""
            feedback = "请选择仅含一个 \(keyTitle) 的 UTF-8 文本文件，大小不超过 16 KB。"
        }
    }
}
