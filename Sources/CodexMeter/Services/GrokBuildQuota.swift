import Foundation
import WebKit

struct GrokBuildQuota: Equatable, Sendable {
    let used: Double
    let reset: Date
    let checked: Date

    // Cursor Models is the first-party pool. Total and API percentages are different pools.
    static func decode(_ data: Data, now: Date) throws -> Self {
        struct Summary: Decodable {
            struct Individual: Decodable {
                struct Plan: Decodable { let autoPercentUsed: Double }
                let plan: Plan
            }
            let individualUsage: Individual
            let billingCycleStart: String
            let billingCycleEnd: String
        }
        let summary = try JSONDecoder().decode(Summary.self, from: data)
        func date(_ text: String) -> Date? {
            (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true))) ??
                (try? Date(text, strategy: .iso8601))
        }
        let used = summary.individualUsage.plan.autoPercentUsed
        guard (0...100).contains(used), let start = date(summary.billingCycleStart),
              let end = date(summary.billingCycleEnd), start <= now, now < end else {
            throw URLError(.cannotParseResponse)
        }
        return Self(used: used, reset: end, checked: now)
    }
}

@MainActor
final class GrokBuildClient: NSObject, WKNavigationDelegate {
    enum Failure: Error { case signIn, unavailable }

    static let dashboard = URL(string: "https://cursor.com/dashboard")!
    private static let endpoint = URL(string: "https://cursor.com/api/usage-summary")!
    private static let session = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "9B612962-39D6-4F17-A7DA-9F68498A829D")!)
    private let ephemeral: Bool

    init(ephemeral: Bool = false) {
        self.ephemeral = ephemeral
        super.init()
    }

    static func makeWebView(ephemeral: Bool = false) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // WebKit owns the login session. No tokens are copied into preferences or widget data.
        configuration.websiteDataStore = ephemeral ? .nonPersistent() : session
        return WKWebView(frame: .zero, configuration: configuration)
    }

    private var browser: WKWebView?
    private var timeout: Task<Void, Never>?
    private var pending: CheckedContinuation<GrokBuildQuota, Error>?

    func load() async throws -> GrokBuildQuota {
        guard pending == nil else { throw Failure.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            let view = Self.makeWebView(ephemeral: ephemeral)
            browser = view
            view.navigationDelegate = self
            view.load(URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                self?.finish(.failure(Failure.unavailable))
            }
        }
    }

    func finish(_ result: Result<GrokBuildQuota, Error>) {
        timeout?.cancel()
        timeout = nil
        browser?.navigationDelegate = nil
        browser?.stopLoading()
        browser = nil
        pending?.resume(with: result)
        pending = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === browser else { return .cancel }
        guard navigationAction.request.url == Self.endpoint else {
            finish(.failure(Failure.signIn))
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard webView === browser else { return .cancel }
        guard let http = navigationResponse.response as? HTTPURLResponse,
              http.url == Self.endpoint, http.statusCode == 200, http.mimeType == "application/json" else {
            let code = (navigationResponse.response as? HTTPURLResponse)?.statusCode
            finish(.failure(code == 401 || code == 403 ? Failure.signIn : Failure.unavailable))
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === browser, webView.url == Self.endpoint else { return }
        webView.evaluateJavaScript("document.body.textContent") { [weak self, weak webView] value, _ in
            guard let self, let webView, webView === self.browser else { return }
            guard let text = value as? String else { self.finish(.failure(Failure.unavailable)); return }
            self.finish(Result { try GrokBuildQuota.decode(Data(text.utf8), now: .now) })
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === browser { finish(.failure(Failure.unavailable)) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === browser { finish(.failure(Failure.unavailable)) }
    }
}
