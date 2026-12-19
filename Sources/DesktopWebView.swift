import SwiftUI
import WebKit

@MainActor
final class BrowserViewModel: ObservableObject {
    @Published var urlString: String = "https://www.google.com"
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var progress: Double = 0.0
    @Published var isLoading: Bool = false

    weak var webView: WKWebView?

    func load(input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetString: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            targetString = trimmed
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            targetString = "https://\(trimmed)"
        } else {
            let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            targetString = "https://www.google.com/search?q=\(encoded)"
        }

        if let url = URL(string: targetString) {
            let desktopURL = rewriteMobileHost(url) ?? url
            webView?.load(URLRequest(url: desktopURL))
        }
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    func rewriteMobileHost(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased() else { return nil }

        if host.hasPrefix("m.") {
            components.host = "www." + host.dropFirst(2)
            return components.url
        } else if host.hasPrefix("mobile.") {
            components.host = "www." + host.dropFirst(7)
            return components.url
        }
        return nil
    }
}

struct DesktopWebView: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()

        // 1. Force desktop layout natively
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()

        // 2. Inject stealth script before any page JS runs (main frame + iframes)
        // IMPORTANT: Do NOT add any WKScriptMessageHandler here, or window.webkit.messageHandlers will leak WKWebView
        let userScript = WKUserScript(
            source: DesktopStealthScript.script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(userScript)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = DesktopStealthScript.macOSSafariUserAgent
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        viewModel.webView = webView
        context.coordinator.observe(webView: webView)

        viewModel.load(input: viewModel.urlString)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let viewModel: BrowserViewModel
        private var observations: [NSKeyValueObservation] = []
        private var lastRewrittenHost: String?

        init(viewModel: BrowserViewModel) {
            self.viewModel = viewModel
        }

        func observe(webView: WKWebView) {
            observations = [
                webView.observe(\.canGoBack, options: .new) { [weak self] wv, _ in
                    Task { @MainActor in self?.viewModel.canGoBack = wv.canGoBack }
                },
                webView.observe(\.canGoForward, options: .new) { [weak self] wv, _ in
                    Task { @MainActor in self?.viewModel.canGoForward = wv.canGoForward }
                },
                webView.observe(\.estimatedProgress, options: .new) { [weak self] wv, _ in
                    Task { @MainActor in self?.viewModel.progress = wv.estimatedProgress }
                },
                webView.observe(\.isLoading, options: .new) { [weak self] wv, _ in
                    Task { @MainActor in self?.viewModel.isLoading = wv.isLoading }
                },
                webView.observe(\.url, options: .new) { [weak self] wv, _ in
                    Task { @MainActor in
                        if let current = wv.url?.absoluteString {
                            self?.viewModel.urlString = current
                        }
                    }
                }
            ]
        }

        // Enforce desktop mode and block mobile app redirects on every navigation
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            preferences.preferredContentMode = .desktop

            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased() else {
                decisionHandler(.cancel, preferences)
                return
            }

            // Block custom URL schemes (youtube://, instagram://, etc.) that try to kick out to native apps
            guard scheme == "http" || scheme == "https" else {
                decisionHandler(.cancel, preferences)
                return
            }

            // Rewrite m. / mobile. subdomains once per host to avoid redirect loops
            if navigationAction.targetFrame?.isMainFrame == true,
               let host = url.host?.lowercased(),
               lastRewrittenHost != host,
               let desktopURL = viewModel.rewriteMobileHost(url) {
                lastRewrittenHost = host
                webView.load(URLRequest(url: desktopURL))
                decisionHandler(.cancel, preferences)
                return
            }

            decisionHandler(.allow, preferences)
        }

        // Keep target="_blank" popups inside the same desktop WebView
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
