import SwiftUI
import UIKit
import WebKit

@MainActor
final class BrowserTab: ObservableObject, Identifiable {
    static let homeURLString = "https://www.google.com"

    let id = UUID()
    let webView: WKWebView

    @Published var urlString: String = BrowserTab.homeURLString
    @Published var title: String = "Google"
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var progress: Double = 0.0
    @Published var isLoading: Bool = false
    @Published var snapshot: UIImage?

    private let navigationDelegate: TabNavigationDelegate
    private var observations: [NSKeyValueObservation] = []

    init(initialURL: URL? = nil, onOpenNewTab: @escaping (URL) -> Void) {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()

        // Inject only into the main frame so verification iframes (Cloudflare Turnstile, etc.) stay untouched.
        let userScript = WKUserScript(
            source: DesktopStealthScript.script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(userScript)

        let webView = WKWebView(frame: .zero, configuration: config)
        // Use iOS WebKit's native User-Agent alongside preferredContentMode = .desktop to avoid UA mismatches.
        webView.customUserAgent = nil
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView

        let delegate = TabNavigationDelegate(onOpenNewTab: onOpenNewTab)
        self.navigationDelegate = delegate
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate

        observeWebView()

        if let startURL = initialURL {
            load(input: startURL.absoluteString)
        } else {
            goHome()
        }
    }

    private func observeWebView() {
        observations = [
            webView.observe(\.canGoBack, options: .new) { [weak self] wv, _ in
                Task { @MainActor in self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: .new) { [weak self] wv, _ in
                Task { @MainActor in self?.canGoForward = wv.canGoForward }
            },
            webView.observe(\.estimatedProgress, options: .new) { [weak self] wv, _ in
                Task { @MainActor in self?.progress = wv.estimatedProgress }
            },
            webView.observe(\.isLoading, options: .new) { [weak self] wv, _ in
                Task { @MainActor in self?.isLoading = wv.isLoading }
            },
            webView.observe(\.title, options: .new) { [weak self] wv, _ in
                Task { @MainActor in
                    let pageTitle = wv.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !pageTitle.isEmpty {
                        self?.title = pageTitle
                    } else if let host = wv.url?.host {
                        self?.title = host
                    }
                }
            },
            webView.observe(\.url, options: .new) { [weak self] wv, _ in
                Task { @MainActor in
                    if let current = wv.url?.absoluteString {
                        self?.urlString = current
                    }
                }
            }
        ]
    }

    func load(input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard let resolvedURL = Self.resolveURLOrSearch(trimmed) else { return }
        let desktopURL = Self.rewriteMobileHost(resolvedURL) ?? resolvedURL
        urlString = desktopURL.absoluteString
        webView.load(URLRequest(url: desktopURL))
    }

    func goHome() {
        load(input: Self.homeURLString)
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func goForward() {
        if webView.canGoForward { webView.goForward() }
    }

    func reloadOrStop() {
        if isLoading {
            webView.stopLoading()
        } else {
            webView.reload()
        }
    }

    func captureSnapshot() {
        guard webView.bounds.width > 0, webView.bounds.height > 0 else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 360
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let image else { return }
            Task { @MainActor in
                self?.snapshot = image
            }
        }
    }

    // Routes valid links/domains directly to the webpage; searches everything else on Google
    static func resolveURLOrSearch(_ input: String) -> URL? {
        let lower = input.lowercased()

        // 1. Explicit http:// or https:// URL
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: input)
        }

        // 2. Plain text with spaces -> always Google Search
        if input.contains(" ") {
            return googleSearchURL(for: input)
        }

        // 3. localhost or IPv4 address (e.g. 192.168.1.1:8080)
        let localOrIPPattern = #"^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?(/.*)?$"#
        if lower.range(of: localOrIPPattern, options: .regularExpression) != nil {
            return URL(string: "http://\(input)")
        }

        // 4. Domain name with valid TLD (e.g. youtube.com, github.com/user, bbc.co.uk)
        let domainPattern = #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}(:\d+)?(/.*)?$"#
        if lower.range(of: domainPattern, options: .regularExpression) != nil {
            return URL(string: "https://\(input)")
        }

        // 5. Single words or non-URLs -> Google Search
        return googleSearchURL(for: input)
    }

    static func googleSearchURL(for query: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }

    static func rewriteMobileHost(_ url: URL) -> URL? {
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

final class TabNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let verificationHosts = [
        "challenges.cloudflare.com",
        "cloudflare.com",
        "hcaptcha.com",
        "recaptcha.net",
        "arkoselabs.com",
        "funcaptcha.com"
    ]

    private let onOpenNewTab: (URL) -> Void
    private var lastRewrittenHost: String?

    init(onOpenNewTab: @escaping (URL) -> Void) {
        self.onOpenNewTab = onOpenNewTab
    }

    private static func isVerificationURL(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        if verificationHosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            return true
        }
        let path = url.path.lowercased()
        if path.hasPrefix("/cdn-cgi/") {
            return true
        }
        if (host == "google.com" || host.hasSuffix(".google.com")) && path.contains("/recaptcha") {
            return true
        }
        return false
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.allowsContentJavaScript = true
        preferences.preferredContentMode = .desktop

        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel, preferences)
            return
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        // Allow internal blank/srcdoc frames needed by Cloudflare Turnstile and other verification widgets.
        if scheme == "about" {
            let raw = url.absoluteString.lowercased()
            if raw == "about:blank" || raw == "about:srcdoc" {
                decisionHandler(.allow, preferences)
                return
            }
            decisionHandler(.cancel, preferences)
            return
        }

        if !isMainFrame && (scheme == "blob" || scheme == "data") {
            decisionHandler(.allow, preferences)
            return
        }

        // Block mobile app deep-link schemes (youtube://, instagram://, etc.)
        guard scheme == "http" || scheme == "https" else {
            decisionHandler(.cancel, preferences)
            return
        }

        // Allow verification requests without host rewriting.
        if Self.isVerificationURL(url) {
            decisionHandler(.allow, preferences)
            return
        }

        if navigationAction.targetFrame?.isMainFrame == true,
           let host = url.host?.lowercased(),
           lastRewrittenHost != host,
           let desktopURL = BrowserTab.rewriteMobileHost(url) {
            lastRewrittenHost = host
            webView.load(URLRequest(url: desktopURL))
            decisionHandler(.cancel, preferences)
            return
        }

        decisionHandler(.allow, preferences)
    }

    // Open target="_blank" HTTP(S) links in a new desktop tab
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            Task { @MainActor in
                self.onOpenNewTab(url)
            }
        }
        return nil
    }
}

@MainActor
final class TabManager: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var activeTabID: UUID = UUID()

    var activeTab: BrowserTab {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs[0]
    }

    init() {
        let first = createTab(url: nil)
        tabs = [first]
        activeTabID = first.id
    }

    private func createTab(url: URL?) -> BrowserTab {
        BrowserTab(initialURL: url) { [weak self] newURL in
            self?.openNewTab(url: newURL)
        }
    }

    func openNewTab(url: URL? = nil) {
        activeTab.captureSnapshot()
        let newTab = createTab(url: url)
        tabs.append(newTab)
        activeTabID = newTab.id
    }

    func selectTab(_ tab: BrowserTab) {
        if activeTabID != tab.id {
            activeTab.captureSnapshot()
            activeTabID = tab.id
        }
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.webView.stopLoading()
        tabs.remove(at: index)

        if tabs.isEmpty {
            let fresh = createTab(url: nil)
            tabs = [fresh]
            activeTabID = fresh.id
        } else if activeTabID == tab.id {
            let nextIndex = max(0, min(index, tabs.count - 1))
            activeTabID = tabs[nextIndex].id
        }
    }

    func closeAllTabs() {
        tabs.forEach { $0.webView.stopLoading() }
        let fresh = createTab(url: nil)
        tabs = [fresh]
        activeTabID = fresh.id
    }
}

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        embed(webView, in: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if uiView.subviews.first !== webView {
            uiView.subviews.forEach { $0.removeFromSuperview() }
            embed(webView, in: uiView)
        }
    }

    private func embed(_ webView: WKWebView, in container: UIView) {
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }
}
