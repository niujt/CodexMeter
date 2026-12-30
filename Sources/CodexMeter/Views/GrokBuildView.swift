import SwiftUI
import WebKit

struct QuotaSourcePicker: View {
    let store: UsageStore
    var body: some View {
        Picker("额度来源", selection: Binding(get: { store.usesGrok }, set: store.selectGrok)) {
            Text("Codex").tag(false)
            Text("Grok Build").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 290)
    }
}

struct GrokBuildView: View {
    let store: UsageStore
    var expanded = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let sample = store.grokSample(at: context.date)
            VStack(alignment: .leading, spacing: expanded ? 20 : 12) {
                HStack {
                    Text("Cursor Models").font(expanded ? .title2.bold() : .headline)
                    Spacer()
                    if store.grokLoading { ProgressView().controlSize(.small) }
                    Button { Task { await store.refresh(userInitiated: true) } } label: {
                        Label("刷新额度", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(store.grokLoading)
                    .help("刷新 Cursor 账户的共享额度")
                }
                Text("Grok 与 Composer 共用此额度。")
                    .font(.callout).foregroundStyle(.secondary)
                if let remaining = sample.recordedRemaining, let percent = sample.recordedPercent {
                    HStack(spacing: expanded ? 24 : 14) {
                        QuotaGauge(sample: sample, diameter: expanded ? 110 : 70, caption: "剩余额度")
                        VStack(alignment: .leading, spacing: 7) {
                            Text("剩余 \(remaining)% · 已用 \(Int(percent.rounded()))%")
                                .font(expanded ? .title2.bold() : .callout.weight(.medium))
                                .monospacedDigit()
                            if let reset = sample.resetsAt {
                                Label("\(reset, format: .dateTime.month().day().hour().minute()) 重置", systemImage: "calendar")
                                    .font(expanded ? .body : .caption)
                            }
                            Text(sample.description).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let message = store.grokMessage {
                    Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button(sample.recordedRemaining == nil ? "登录 Cursor 网页" : "管理网页登录") {
                    GrokLoginWindow.shared.open(store: store)
                }
                .buttonStyle(.bordered)
                .help("在应用内打开 Cursor 网页，登录或管理当前账户")
            }
        }
    }
}

private struct GrokLoginPage: NSViewRepresentable {
    let browser: WKWebView
    func makeNSView(context: Context) -> WKWebView {
        return browser
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

@MainActor
final class GrokLoginWindow: NSObject, NSWindowDelegate, WKNavigationDelegate {
    static let shared = GrokLoginWindow()
    private var window: NSWindow?

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, panel === window else { return }
        window = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.request.url?.scheme == "https" else { return .cancel }
        if action.targetFrame == nil {
            webView.load(action.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showLoadFailure(error)
    }

    private func showLoadFailure(_ error: Error) {
        guard (error as? URLError)?.code != .cancelled else { return }
        window?.title = "登录页加载失败，请重新加载"
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        window?.title = "Grok Build · " + (webView.url?.host() ?? "Cursor 网页登录")
    }

    func open(store: UsageStore) {
        NSApp.activate(ignoringOtherApps: true)
        if let window, window.isVisible { window.makeKeyAndOrderFront(nil); return }
        let browser = GrokBuildClient.makeWebView()
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 680),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        browser.navigationDelegate = self
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.title = "正在打开 Cursor 官方登录页…"
        panel.contentView = NSHostingView(rootView: VStack(spacing: 0) {
            GrokLoginPage(browser: browser)
            Divider()
            HStack {
                Button("重新加载") { browser.load(URLRequest(url: GrokBuildClient.dashboard)) }
                GrokLoginProgress(browser: browser)
                Spacer()
                Button("完成登录并同步") { [weak panel] in
                    panel?.close()
                    store.syncGrokLogin()
                }.buttonStyle(.borderedProminent)
            }.padding()
        })
        panel.center()
        window = panel
        panel.makeKeyAndOrderFront(nil)
        browser.load(URLRequest(url: GrokBuildClient.dashboard))
    }
}

private struct GrokLoginProgress: View {
    let browser: WKWebView
    @State private var loading = true

    var body: some View {
        HStack {
            if loading {
                ProgressView().controlSize(.small)
                Text("正在加载登录页…")
            } else {
                Text("进入控制台后点击同步。").foregroundStyle(.secondary)
            }
        }
        .onReceive(browser.publisher(for: \.isLoading)) { loading = $0 }
    }
}
