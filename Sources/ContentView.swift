import SwiftUI
import WebKit
import Combine
import UIKit

// MARK: - Data Models

struct FavoriteItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var colorHex: String
}

struct HistoryItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var date: Date
}

struct ReadingListItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var addedDate: Date
}

enum StartPageSection: Int, CaseIterable {
    case favorites = 0
    case bookmarks = 1
    case readingList = 2
    case history = 3

    var iconName: String {
        switch self {
        case .favorites: return "square.grid.3x3.fill"
        case .bookmarks: return "book"
        case .readingList: return "eyeglasses"
        case .history: return "clock"
        }
    }

    var title: String {
        switch self {
        case .favorites: return "Start Page"
        case .bookmarks: return "Bookmarks"
        case .readingList: return "Reading List"
        case .history: return "History"
        }
    }
}

// MARK: - Color Hex Helper

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (90, 100, 120)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 1.0
        )
    }
}

// MARK: - Liquid Glass Styling

struct LiquidGlassCapsule: ViewModifier {
    var darkTint: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(darkTint ? Color.black.opacity(0.32) : Color.white.opacity(0.08))
                }
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.45),
                                Color.white.opacity(0.12),
                                Color.white.opacity(0.25)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
            )
            .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 5)
    }
}

struct LiquidGlassCircle: ViewModifier {
    var darkTint: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(darkTint ? Color.black.opacity(0.30) : Color.white.opacity(0.08))
                }
            )
            .overlay(
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.45),
                                Color.white.opacity(0.12),
                                Color.white.opacity(0.25)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
            )
            .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 4)
    }
}

extension View {
    func liquidGlassCapsule(darkTint: Bool = false) -> some View {
        modifier(LiquidGlassCapsule(darkTint: darkTint))
    }

    func liquidGlassCircle(darkTint: Bool = false) -> some View {
        modifier(LiquidGlassCircle(darkTint: darkTint))
    }
}

// MARK: - Keyboard Observer (Detects Webpage Form Input)

final class KeyboardObserver: ObservableObject {
    @Published var isVisible: Bool = false
    private var cancellables = Set<AnyCancellable>()

    init() {
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                    self?.isVisible = true
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                    self?.isVisible = false
                }
            }
            .store(in: &cancellables)
    }
}

// MARK: - Adaptive Dark Mode Script

private enum AdaptiveDarkModeScript {
    static let enableJS = """
    (function() {
        var existing = document.getElementById('avenger-adaptive-dark-style');
        if (existing) return;
        var bg = window.getComputedStyle(document.body || document.documentElement).backgroundColor;
        var isLight = true;
        if (bg && bg !== 'rgba(0, 0, 0, 0)' && bg !== 'transparent') {
            var match = bg.match(/\\d+/g);
            if (match && match.length >= 3) {
                var lum = (0.299 * Number(match[0]) + 0.587 * Number(match[1]) + 0.114 * Number(match[2]));
                if (lum < 120) isLight = false;
            }
        }
        if (!isLight) return;
        var style = document.createElement('style');
        style.id = 'avenger-adaptive-dark-style';
        style.textContent = `
            html { filter: invert(0.92) hue-rotate(180deg) !important; background: #121212 !important; }
            img, video, picture, canvas, iframe, [style*="background-image"] {
                filter: invert(1) hue-rotate(180deg) !important;
            }
        `;
        (document.head || document.documentElement).appendChild(style);
    })();
    """

    static let disableJS = """
    (function() {
        var existing = document.getElementById('avenger-adaptive-dark-style');
        if (existing) existing.remove();
    })();
    """
}

// MARK: - Browser Tab Model (Each Tab Owns Its Live WKWebView)

final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate {
    let id = UUID()
    let isPrivate: Bool

    @Published var isStartPage: Bool = true
    @Published var title: String = "Start Page"
    @Published var urlString: String = ""
    @Published var displayHost: String = ""
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var snapshot: UIImage?
    @Published var isScrolledCompact: Bool = false

    let webView: WKWebView
    var onRecordHistory: ((String, String) -> Void)?
    var isAdaptiveDarkEnabled: Bool = false
    private var observations: [NSKeyValueObservation] = []
    private var lastScrollY: CGFloat = 0

    init(isPrivate: Bool, adaptiveDark: Bool, desktopMode: Bool) {
        self.isPrivate = isPrivate
        self.isAdaptiveDarkEnabled = adaptiveDark

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        if isPrivate {
            config.websiteDataStore = .nonPersistent()
        }

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.delegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor.systemBackground
        applyDesktopMode(desktopMode, reload: false)
        setupObservers()
    }

    private func setupObservers() {
        observations = [
            webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.canGoForward = wv.canGoForward }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.isLoading = wv.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.estimatedProgress = wv.estimatedProgress }
            },
            webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
                DispatchQueue.main.async {
                    guard let self = self, !self.isStartPage else { return }
                    let pageTitle = (wv.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    self.title = pageTitle.isEmpty ? self.displayHost : pageTitle
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                DispatchQueue.main.async {
                    guard let self = self, let url = wv.url, !self.isStartPage else { return }
                    self.urlString = url.absoluteString
                    self.displayHost = Self.cleanHost(from: url)
                }
            }
        ]
    }

    static func cleanHost(from url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func loadInput(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetURL: URL?
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            targetURL = URL(string: trimmed)
        } else if !trimmed.contains(" ") && (trimmed.contains(".") || trimmed.lowercased().hasPrefix("localhost")) {
            targetURL = URL(string: "https://\(trimmed)")
        } else {
            let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            targetURL = URL(string: "https://www.google.com/search?q=\(encoded)")
        }

        guard let url = targetURL else { return }
        isStartPage = false
        isScrolledCompact = false
        urlString = url.absoluteString
        displayHost = Self.cleanHost(from: url)
        title = displayHost
        webView.load(URLRequest(url: url))
    }

    func goHome() {
        webView.stopLoading()
        isStartPage = true
        isScrolledCompact = false
        title = "Start Page"
        urlString = ""
        displayHost = ""
    }

    func goBackOrHome() {
        if webView.canGoBack {
            webView.goBack()
        } else {
            goHome()
        }
    }

    func applyAdaptiveDarkMode(_ enabled: Bool) {
        isAdaptiveDarkEnabled = enabled
        guard !isStartPage else { return }
        webView.evaluateJavaScript(enabled ? AdaptiveDarkModeScript.enableJS : AdaptiveDarkModeScript.disableJS)
    }

    func applyDesktopMode(_ enabled: Bool, reload: Bool = true) {
        if enabled {
            webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        } else {
            webView.customUserAgent = nil
        }
        if reload && !isStartPage {
            webView.reload()
        }
    }

    func captureSnapshot() {
        guard !isStartPage, webView.bounds.width > 10, webView.bounds.height > 10 else { return }
        let config = WKSnapshotConfiguration()
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            if let image = image {
                DispatchQueue.main.async {
                    self?.snapshot = image
                }
            }
        }
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if isAdaptiveDarkEnabled {
            webView.evaluateJavaScript(AdaptiveDarkModeScript.enableJS)
        }
        guard !isPrivate, !isStartPage, let url = webView.url?.absoluteString else { return }
        let pageTitle = (webView.title ?? "").isEmpty ? displayHost : (webView.title ?? displayHost)
        onRecordHistory?(pageTitle, url)
    }

    // MARK: WKUIDelegate (Handle target="_blank" links)
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    // MARK: UIScrollViewDelegate (Compact Pill on Scroll Down)
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isStartPage else { return }
        let y = scrollView.contentOffset.y
        let delta = y - lastScrollY

        if y > 60 && delta > 14 && !isScrolledCompact {
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                    self.isScrolledCompact = true
                }
            }
        } else if (delta < -14 || y <= 10) && isScrolledCompact {
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                    self.isScrolledCompact = false
                }
            }
        }
        lastScrollY = y
    }
}

// MARK: - Browser ViewModel

final class BrowserViewModel: ObservableObject {
    @Published var normalTabs: [BrowserTab] = []
    @Published var privateTabs: [BrowserTab] = []
    @Published var isPrivateMode: Bool = false {
        didSet { bindActiveTabObserver() }
    }
    @Published var activeNormalTabID: UUID
    @Published var activePrivateTabID: UUID

    @Published var startPageSection: StartPageSection = .favorites
    @Published var favorites: [FavoriteItem] = [] { didSet { saveFavorites() } }
    @Published var history: [HistoryItem] = [] { didSet { saveHistory() } }
    @Published var readingList: [ReadingListItem] = [] { didSet { saveReadingList() } }

    @Published var adaptiveDarkMode: Bool {
        didSet {
            UserDefaults.standard.set(adaptiveDarkMode, forKey: Keys.adaptiveDark)
            (normalTabs + privateTabs).forEach { $0.applyAdaptiveDarkMode(adaptiveDarkMode) }
        }
    }

    @Published var desktopMode: Bool {
        didSet {
            UserDefaults.standard.set(desktopMode, forKey: Keys.desktopMode)
            (normalTabs + privateTabs).forEach { $0.applyDesktopMode(desktopMode) }
        }
    }

    @Published var showWhatsNewCard: Bool {
        didSet { UserDefaults.standard.set(showWhatsNewCard, forKey: Keys.whatsNew) }
    }

    @Published var showAllFavorites: Bool = true
    private var activeTabCancellable: AnyCancellable?

    private enum Keys {
        static let favorites = "browser_favorites_v2"
        static let history = "browser_history_v2"
        static let readingList = "browser_reading_list_v2"
        static let adaptiveDark = "browser_adaptive_dark_v2"
        static let desktopMode = "browser_desktop_mode_v2"
        static let whatsNew = "browser_whats_new_v2"
    }

    init() {
        let savedDark = UserDefaults.standard.bool(forKey: Keys.adaptiveDark)
        let savedDesktop = UserDefaults.standard.bool(forKey: Keys.desktopMode)
        let savedWhatsNew = UserDefaults.standard.object(forKey: Keys.whatsNew) as? Bool ?? true

        self.adaptiveDarkMode = savedDark
        self.desktopMode = savedDesktop
        self.showWhatsNewCard = savedWhatsNew

        let initialNormal = BrowserTab(isPrivate: false, adaptiveDark: savedDark, desktopMode: savedDesktop)
        let initialPrivate = BrowserTab(isPrivate: true, adaptiveDark: savedDark, desktopMode: savedDesktop)
        self.normalTabs = [initialNormal]
        self.privateTabs = [initialPrivate]
        self.activeNormalTabID = initialNormal.id
        self.activePrivateTabID = initialPrivate.id

        loadStoredData()
        attachHistoryCallback(to: initialNormal)
        bindActiveTabObserver()
    }

    var currentTabs: [BrowserTab] {
        isPrivateMode ? privateTabs : normalTabs
    }

    var activeTab: BrowserTab {
        if isPrivateMode {
            return privateTabs.first(where: { $0.id == activePrivateTabID }) ?? privateTabs[0]
        } else {
            return normalTabs.first(where: { $0.id == activeNormalTabID }) ?? normalTabs[0]
        }
    }

    private func bindActiveTabObserver() {
        activeTabCancellable = activeTab.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    private func attachHistoryCallback(to tab: BrowserTab) {
        tab.onRecordHistory = { [weak self] title, url in
            DispatchQueue.main.async {
                self?.recordHistory(title: title, url: url)
            }
        }
    }

    func selectTab(_ tab: BrowserTab) {
        if isPrivateMode {
            activePrivateTabID = tab.id
        } else {
            activeNormalTabID = tab.id
        }
        bindActiveTabObserver()
    }

    @discardableResult
    func createNewTab(inPrivate: Bool? = nil) -> BrowserTab {
        let privateFlag = inPrivate ?? isPrivateMode
        let tab = BrowserTab(isPrivate: privateFlag, adaptiveDark: adaptiveDarkMode, desktopMode: desktopMode)
        if !privateFlag { attachHistoryCallback(to: tab) }

        if privateFlag {
            privateTabs.append(tab)
            activePrivateTabID = tab.id
        } else {
            normalTabs.append(tab)
            activeNormalTabID = tab.id
        }
        bindActiveTabObserver()
        return tab
    }

    func closeTab(_ tab: BrowserTab) {
        if tab.isPrivate {
            privateTabs.removeAll { $0.id == tab.id }
            if privateTabs.isEmpty {
                let fresh = BrowserTab(isPrivate: true, adaptiveDark: adaptiveDarkMode, desktopMode: desktopMode)
                privateTabs = [fresh]
                activePrivateTabID = fresh.id
            } else if activePrivateTabID == tab.id {
                activePrivateTabID = privateTabs.last!.id
            }
        } else {
            normalTabs.removeAll { $0.id == tab.id }
            if normalTabs.isEmpty {
                let fresh = BrowserTab(isPrivate: false, adaptiveDark: adaptiveDarkMode, desktopMode: desktopMode)
                attachHistoryCallback(to: fresh)
                normalTabs = [fresh]
                activeNormalTabID = fresh.id
            } else if activeNormalTabID == tab.id {
                activeNormalTabID = normalTabs.last!.id
            }
        }
        bindActiveTabObserver()
    }

    func closeAllCurrentTabs() {
        if isPrivateMode {
            let fresh = BrowserTab(isPrivate: true, adaptiveDark: adaptiveDarkMode, desktopMode: desktopMode)
            privateTabs = [fresh]
            activePrivateTabID = fresh.id
        } else {
            let fresh = BrowserTab(isPrivate: false, adaptiveDark: adaptiveDarkMode, desktopMode: desktopMode)
            attachHistoryCallback(to: fresh)
            normalTabs = [fresh]
            activeNormalTabID = fresh.id
        }
        bindActiveTabObserver()
    }

    // MARK: Persistence & Actions
    func addFavorite(title: String, url: String) {
        let palette = ["#00A884", "#E91E63", "#FF6B00", "#1E88E5", "#F9A825", "#8E24AA", "#455A64", "#D81B60"]
        let color = palette[favorites.count % palette.count]
        var normalized = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.lowercased().hasPrefix("http://") && !normalized.lowercased().hasPrefix("https://") {
            normalized = "https://\(normalized)"
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites.append(FavoriteItem(title: cleanTitle.isEmpty ? normalized : cleanTitle, url: normalized, colorHex: color))
    }

    func removeFavorite(_ item: FavoriteItem) {
        favorites.removeAll { $0.id == item.id }
    }

    func addToReadingList(title: String, url: String) {
        guard !url.isEmpty else { return }
        readingList.removeAll { $0.url == url }
        readingList.insert(ReadingListItem(title: title.isEmpty ? url : title, url: url, addedDate: Date()), at: 0)
    }

    func removeFromReadingList(_ item: ReadingListItem) {
        readingList.removeAll { $0.id == item.id }
    }

    func recordHistory(title: String, url: String) {
        guard !url.isEmpty, url != "about:blank" else { return }
        if let first = history.first, first.url == url { return }
        history.insert(HistoryItem(title: title, url: url, date: Date()), at: 0)
        if history.count > 200 {
            history = Array(history.prefix(200))
        }
    }

    func clearHistory() {
        history.removeAll()
    }

    private func loadStoredData() {
        if let data = UserDefaults.standard.data(forKey: Keys.favorites),
           let decoded = try? JSONDecoder().decode([FavoriteItem].self, from: data), !decoded.isEmpty {
            favorites = decoded
        } else {
            favorites = [
                FavoriteItem(title: "Google", url: "https://www.google.com", colorHex: "#1E88E5"),
                FavoriteItem(title: "YouTube", url: "https://www.youtube.com", colorHex: "#E91E63"),
                FavoriteItem(title: "GitHub", url: "https://github.com", colorHex: "#2D333B"),
                FavoriteItem(title: "Wikipedia", url: "https://www.wikipedia.org", colorHex: "#546E7A"),
                FavoriteItem(title: "123Apps", url: "https://123apps.com", colorHex: "#29B6F6"),
                FavoriteItem(title: "TinyWow", url: "https://tinywow.com", colorHex: "#3949AB"),
                FavoriteItem(title: "Instagram", url: "https://www.instagram.com", colorHex: "#D81B60"),
                FavoriteItem(title: "ChatGPT", url: "https://chatgpt.com", colorHex: "#00A884")
            ]
        }

        if let data = UserDefaults.standard.data(forKey: Keys.history),
           let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            history = decoded
        }

        if let data = UserDefaults.standard.data(forKey: Keys.readingList),
           let decoded = try? JSONDecoder().decode([ReadingListItem].self, from: data) {
            readingList = decoded
        }
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: Keys.favorites)
        }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Keys.history)
        }
    }

    private func saveReadingList() {
        if let data = try? JSONEncoder().encode(readingList) {
            UserDefaults.standard.set(data, forKey: Keys.readingList)
        }
    }
}

// MARK: - Persistent WKWebView Container

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        attach(webView, to: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if uiView.subviews.first !== webView {
            uiView.subviews.forEach { $0.removeFromSuperview() }
            attach(webView, to: uiView)
        }
    }

    private func attach(_ wv: WKWebView, to container: UIView) {
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: container.topAnchor),
            wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }
}

// MARK: - Smart URL TextField (Select-All on Tap + Rightmost Clear Button)

struct AddressTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var placeholder: String
    var onCommit: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.delegate = context.coordinator
        tf.placeholder = placeholder
        tf.textColor = .white
        tf.tintColor = .systemBlue
        tf.font = .systemFont(ofSize: 16, weight: .regular)
        tf.keyboardType = .webSearch
        tf.returnKeyType = .go
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.clearButtonMode = .whileEditing
        tf.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.6)]
        )
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AddressTextField
        init(_ parent: AddressTextField) { self.parent = parent }

        @objc func textChanged(_ sender: UITextField) {
            parent.text = sender.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                if !self.parent.isFocused {
                    self.parent.isFocused = true
                }
                textField.selectAll(nil)
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                if self.parent.isFocused {
                    self.parent.isFocused = false
                }
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onCommit()
            textField.resignFirstResponder()
            return true
        }
    }
}

// MARK: - Share Sheet

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Abstract Start Page Wallpaper (Matches Pic 1 & Pic 2)

struct StartPageWallpaper: View {
    var isPrivate: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: isPrivate
                        ? [Color(hex: "#1C1F2B"), Color(hex: "#12141C"), Color(hex: "#232838")]
                        : [Color(hex: "#D6A3AD"), Color(hex: "#452336"), Color(hex: "#4B5D6B")],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Diagonal geometric band mimicking Safari's modern wallpaper
                Path { path in
                    path.move(to: CGPoint(x: geo.size.width * 0.72, y: 0))
                    path.addLine(to: CGPoint(x: geo.size.width, y: 0))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                    path.addLine(to: CGPoint(x: geo.size.width * 0.18, y: geo.size.height))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: isPrivate
                            ? [Color(hex: "#2C3245").opacity(0.6), Color(hex: "#181C26").opacity(0.9)]
                            : [Color(hex: "#3B1F30").opacity(0.85), Color(hex: "#5A6C7A").opacity(0.75)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                Path { path in
                    path.move(to: CGPoint(x: geo.size.width, y: geo.size.height * 0.18))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                    path.addLine(to: CGPoint(x: geo.size.width * 0.48, y: geo.size.height))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: isPrivate
                            ? [Color(hex: "#202533").opacity(0.8), Color(hex: "#11131B")]
                            : [Color(hex: "#596978").opacity(0.8), Color(hex: "#67798A").opacity(0.6)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Favicon Tile View

struct FavoriteTileIcon: View {
    let item: FavoriteItem
    var size: CGFloat = 68

    private var faviconURL: URL? {
        guard let host = URL(string: item.url)?.host else { return nil }
        return URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\(host)")
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Color(hex: item.colorHex))

            if let url = faviconURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        ZStack {
                            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                                .fill(Color.white)
                            image
                                .resizable()
                                .scaledToFit()
                                .frame(width: size * 0.62, height: size * 0.62)
                        }
                    default:
                        monogram
                    }
                }
            } else {
                monogram
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .shadow(color: Color.black.opacity(0.22), radius: 5, x: 0, y: 3)
    }

    private var monogram: some View {
        Text(String(item.title.prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
    }
}

// MARK: - Start Page View (Pic 2: 4-Segment Bar, Adaptive Dark Card, Favorites, Bookmarks, Reading List, History)

struct StartPageView: View {
    @ObservedObject var vm: BrowserViewModel
    var onOpenURL: (String) -> Void
    var onAddFavoriteTap: () -> Void

    @State private var historySearch: String = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)

    var body: some View {
        ZStack {
            StartPageWallpaper(isPrivate: vm.isPrivateMode)

            VStack(spacing: 0) {
                // Top Floating 4-Icon Segmented Pill (Pic 2)
                HStack(spacing: 0) {
                    ForEach(StartPageSection.allCases, id: \.self) { section in
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                vm.startPageSection = section
                            }
                        } label: {
                            Image(systemName: section.iconName)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                                .background(
                                    Capsule()
                                        .fill(vm.startPageSection == section ? Color.black.opacity(0.28) : Color.clear)
                                )
                        }
                    }
                }
                .padding(4)
                .liquidGlassCapsule()
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 14)

                // Active Section Content
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        switch vm.startPageSection {
                        case .favorites:
                            favoritesSectionView
                        case .bookmarks:
                            bookmarksSectionView
                        case .readingList:
                            readingListSectionView
                        case .history:
                            historySectionView
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 110)
                }
            }
        }
    }

    // MARK: 1. Start Page / Favorites (Pic 2)
    private var favoritesSectionView: some View {
        VStack(alignment: .leading, spacing: 22) {
            if vm.showWhatsNewCard {
                whatsNewAdaptiveDarkCard
            }

            // Favorites Header + Show Less / Show More
            HStack {
                Text(vm.isPrivateMode ? "Private Favorites" : "Favorites")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)

                Spacer()

                Button {
                    onAddFavoriteTap()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.85))
                }
                .padding(.trailing, 8)

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        vm.showAllFavorites.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(vm.showAllFavorites ? "Show Less" : "Show More")
                            .font(.system(size: 15, weight: .semibold))
                        Image(systemName: vm.showAllFavorites ? "chevron.down" : "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .foregroundColor(.white.opacity(0.92))
                }
            }

            let displayedFavorites = vm.showAllFavorites ? vm.favorites : Array(vm.favorites.prefix(8))

            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(displayedFavorites) { item in
                    Button {
                        onOpenURL(item.url)
                    } label: {
                        VStack(spacing: 7) {
                            FavoriteTileIcon(item: item, size: 68)
                            Text(item.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(height: 32, alignment: .top)
                        }
                    }
                    .contextMenu {
                        Button {
                            onOpenURL(item.url)
                        } label: {
                            Label("Open", systemImage: "safari")
                        }
                        Button(role: .destructive) {
                            vm.removeFavorite(item)
                        } label: {
                            Label("Remove Favorite", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private var whatsNewAdaptiveDarkCard: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 14) {
                Text("What's New in Browser")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 6)

                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color.blue.opacity(0.25))
                            .frame(width: 40, height: 40)
                        Image(systemName: "circle.lefthalf.filled")
                            .font(.system(size: 22))
                            .foregroundColor(.blue)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Adaptive Dark Mode")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundColor(.white)
                            Spacer()
                            Toggle("", isOn: $vm.adaptiveDarkMode)
                                .labelsHidden()
                                .tint(.blue)
                        }
                        Text("Automatically apply a dark appearance to websites that don't provide their own.")
                            .font(.system(size: 14))
                            .foregroundColor(.white.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(20)
            .background(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(Color.black.opacity(0.28))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8)
            )

            Button {
                withAnimation { vm.showWhatsNewCard = false }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.black.opacity(0.7), .white.opacity(0.75))
            }
            .padding(14)
        }
    }

    // MARK: 2. Bookmarks List
    private var bookmarksSectionView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Bookmarks")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button {
                    onAddFavoriteTap()
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .liquidGlassCapsule()
                }
            }

            glassListContainer {
                if vm.favorites.isEmpty {
                    emptyRow("No bookmarks yet.")
                } else {
                    ForEach(vm.favorites) { item in
                        HStack(spacing: 12) {
                            FavoriteTileIcon(item: item, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                Text(item.url)
                                    .font(.system(size: 12))
                                    .foregroundColor(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                vm.removeFavorite(item)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.white.opacity(0.6))
                            }
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture { onOpenURL(item.url) }
                        if item.id != vm.favorites.last?.id {
                            Divider().background(Color.white.opacity(0.15))
                        }
                    }
                }
            }
        }
    }

    // MARK: 3. Reading List
    private var readingListSectionView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reading List")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)

            glassListContainer {
                if vm.readingList.isEmpty {
                    emptyRow("Save pages from the page menu (•••) to read them later.")
                } else {
                    ForEach(vm.readingList) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "eyeglasses")
                                .font(.system(size: 18))
                                .foregroundColor(.white.opacity(0.85))
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(Color.white.opacity(0.15)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(item.url)
                                    .font(.system(size: 12))
                                    .foregroundColor(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                vm.removeFromReadingList(item)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.white.opacity(0.55))
                            }
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture { onOpenURL(item.url) }
                        if item.id != vm.readingList.last?.id {
                            Divider().background(Color.white.opacity(0.15))
                        }
                    }
                }
            }
        }
    }

    // MARK: 4. History
    private var historySectionView: some View {
        let filtered = historySearch.isEmpty
            ? vm.history
            : vm.history.filter {
                $0.title.localizedCaseInsensitiveContains(historySearch) ||
                $0.url.localizedCaseInsensitiveContains(historySearch)
            }

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("History")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                if !vm.history.isEmpty {
                    Button {
                        vm.clearHistory()
                    } label: {
                        Text("Clear")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.red.opacity(0.9))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .liquidGlassCapsule()
                    }
                }
            }

            // Search History Field
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.white.opacity(0.7))
                TextField("Search History", text: $historySearch)
                    .foregroundColor(.white)
                if !historySearch.isEmpty {
                    Button { historySearch = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .liquidGlassCapsule(darkTint: true)

            glassListContainer {
                if filtered.isEmpty {
                    emptyRow(vm.history.isEmpty ? "No browsing history yet." : "No matching history entries.")
                } else {
                    ForEach(filtered) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "clock")
                                .foregroundColor(.white.opacity(0.75))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text("\(item.url) • \(item.date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture { onOpenURL(item.url) }
                        if item.id != filtered.last?.id {
                            Divider().background(Color.white.opacity(0.15))
                        }
                    }
                }
            }
        }
    }

    private func glassListContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black.opacity(0.28))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
        )
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundColor(.white.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
    }
}

// MARK: - Tab Switcher Overlay (Pic 1 Exact Layout)

struct TabSwitcherView: View {
    @ObservedObject var vm: BrowserViewModel
    @Binding var isPresented: Bool

    @State private var isSearchingTabs: Bool = false
    @State private var tabSearchText: String = ""

    private var filteredTabs: [BrowserTab] {
        let source = vm.currentTabs
        guard !tabSearchText.isEmpty else { return source }
        return source.filter {
            $0.title.localizedCaseInsensitiveContains(tabSearchText) ||
            $0.urlString.localizedCaseInsensitiveContains(tabSearchText)
        }
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: "#2D3642"), Color(hex: "#181E25"), Color(hex: "#1C242D")],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top Bar (Pic 1: Left Search Circle, Right More Circle)
                HStack(spacing: 12) {
                    if isSearchingTabs {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.white.opacity(0.75))
                            TextField("Search Tabs", text: $tabSearchText)
                                .foregroundColor(.white)
                            Button {
                                withAnimation {
                                    tabSearchText = ""
                                    isSearchingTabs = false
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.white.opacity(0.7))
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .liquidGlassCapsule()
                    } else {
                        Button {
                            withAnimation { isSearchingTabs = true }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .liquidGlassCircle()
                        }

                        Spacer()
                    }

                    Menu {
                        Button {
                            vm.createNewTab()
                            withAnimation { isPresented = false }
                        } label: {
                            Label("New Tab", systemImage: "plus")
                        }

                        Toggle(isOn: $vm.adaptiveDarkMode) {
                            Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled")
                        }

                        Toggle(isOn: $vm.desktopMode) {
                            Label("Request Desktop Website", systemImage: "desktopcomputer")
                        }

                        Divider()

                        Button(role: .destructive) {
                            vm.closeAllCurrentTabs()
                        } label: {
                            Label("Close All Tabs", systemImage: "xmark.square")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 46, height: 46)
                            .liquidGlassCircle()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)

                // Center Tab Cards (Single centered preview card like Pic 1 when 1 tab, 2-column grid when multiple)
                ScrollView(showsIndicators: false) {
                    if filteredTabs.count == 1, let singleTab = filteredTabs.first {
                        TabPreviewCard(
                            tab: singleTab,
                            vm: vm,
                            isSelected: singleTab.id == vm.activeTab.id,
                            isSingleCard: true,
                            onSelect: {
                                vm.selectTab(singleTab)
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                    isPresented = false
                                }
                            },
                            onClose: { vm.closeTab(singleTab) }
                        )
                        .padding(.top, 26)
                        .padding(.horizontal, 54)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 22) {
                            ForEach(filteredTabs) { tab in
                                TabPreviewCard(
                                    tab: tab,
                                    vm: vm,
                                    isSelected: tab.id == vm.activeTab.id,
                                    isSingleCard: false,
                                    onSelect: {
                                        vm.selectTab(tab)
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                            isPresented = false
                                        }
                                    },
                                    onClose: { vm.closeTab(tab) }
                                )
                            }
                        }
                        .padding(.top, 22)
                        .padding(.horizontal, 18)
                    }
                }
                .padding(.bottom, 16)

                // Bottom Bar (Pic 1: [+]  [ Private | Start Page ]  [✓])
                HStack(spacing: 12) {
                    Button {
                        vm.createNewTab()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            isPresented = false
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .liquidGlassCircle()
                    }

                    // Private | Start Page Segmented Pill
                    HStack(spacing: 0) {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                vm.isPrivateMode = true
                            }
                        } label: {
                            Text("Private")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(vm.isPrivateMode ? .white : .white.opacity(0.55))
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    Capsule()
                                        .fill(vm.isPrivateMode ? Color.white.opacity(0.22) : Color.clear)
                                )
                        }

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                vm.isPrivateMode = false
                            }
                        } label: {
                            Text(vm.normalTabs.count == 1 ? "Start Page" : "\(vm.normalTabs.count) Tabs")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(!vm.isPrivateMode ? .white : .white.opacity(0.55))
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    Capsule()
                                        .fill(!vm.isPrivateMode ? Color.white.opacity(0.22) : Color.clear)
                                )
                        }
                    }
                    .padding(4)
                    .liquidGlassCapsule(darkTint: true)

                    // Done Checkmark Circle (Blue like Pic 1)
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            isPresented = false
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .background(Circle().fill(Color.blue))
                            .shadow(color: Color.blue.opacity(0.4), radius: 8, x: 0, y: 4)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
        }
    }
}

struct TabPreviewCard: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var vm: BrowserViewModel
    let isSelected: Bool
    let isSingleCard: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if tab.isStartPage {
                        miniStartPagePreview
                    } else if let snap = tab.snapshot {
                        Image(uiImage: snap)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            Color(hex: "#1C2128")
                            VStack(spacing: 8) {
                                Image(systemName: "globe")
                                    .font(.system(size: 30))
                                    .foregroundColor(.white.opacity(0.5))
                                Text(tab.displayHost.isEmpty ? tab.title : tab.displayHost)
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.7))
                            }
                        }
                    }
                }
                .frame(height: isSingleCard ? 360 : 210)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(isSelected ? Color.white.opacity(0.65) : Color.white.opacity(0.18), lineWidth: isSelected ? 2 : 1)
                )
                .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.white, .black.opacity(0.55))
                }
                .padding(10)
            }
            .onTapGesture(perform: onSelect)

            // Tab Label underneath card (Pic 1: grid icon + "Start Page")
            HStack(spacing: 6) {
                Image(systemName: tab.isStartPage ? "square.grid.3x3.fill" : "globe")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.85))
                Text(tab.isStartPage ? "Start Page" : tab.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
        }
    }

    private var miniStartPagePreview: some View {
        ZStack {
            StartPageWallpaper(isPrivate: tab.isPrivate)
            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.black.opacity(0.35))
                    .frame(height: isSingleCard ? 85 : 50)
                    .overlay(
                        VStack(spacing: 4) {
                            Text("Adaptive Dark Mode")
                                .font(.system(size: isSingleCard ? 13 : 9, weight: .bold))
                                .foregroundColor(.white)
                            Text("Start Page")
                                .font(.system(size: isSingleCard ? 10 : 8))
                                .foregroundColor(.white.opacity(0.7))
                        }
                    )

                Text("Favorites")
                    .font(.system(size: isSingleCard ? 13 : 9, weight: .bold))
                    .foregroundColor(.white)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) {
                    ForEach(vm.favorites.prefix(8)) { fav in
                        FavoriteTileIcon(item: fav, size: isSingleCard ? 46 : 28)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(isSingleCard ? 14 : 10)
        }
    }
}

// MARK: - Add Favorite Sheet

struct AddFavoriteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var title: String
    @State var url: String
    var onSave: (String, String) -> Void

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Favorite Details")) {
                    TextField("Name (e.g. GitHub)", text: $title)
                    TextField("Website URL (e.g. github.com)", text: $url)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Add Favorite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(title, url)
                        dismiss()
                    }
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - Main ContentView

struct ContentView: View {
    @StateObject private var vm = BrowserViewModel()
    @StateObject private var keyboard = KeyboardObserver()

    @State private var addressText: String = ""
    @State private var isAddressBarFocused: Bool = false
    @State private var showTabSwitcher: Bool = false
    @State private var showAddFavoriteSheet: Bool = false
    @State private var showShareSheet: Bool = false

    /// Pic 3 behavior:
    /// When user is on a webpage and typing inside a web form (keyboard active, URL bar NOT focused)
    /// OR scrolling down, the bottom bar crops into a small floating pill showing only the domain.
    /// It activates ONLY when explicitly tapped.
    private var shouldShowCompactPill: Bool {
        guard !vm.activeTab.isStartPage else { return false }
        guard !isAddressBarFocused else { return false }
        return keyboard.isVisible || vm.activeTab.isScrolledCompact
    }

    var body: some View {
        ZStack {
            // Layer 1: Active Webpage or Start Page
            Group {
                if vm.activeTab.isStartPage {
                    StartPageView(
                        vm: vm,
                        onOpenURL: { openURL($0) },
                        onAddFavoriteTap: { showAddFavoriteSheet = true }
                    )
                } else {
                    ZStack(alignment: .top) {
                        WebViewContainer(webView: vm.activeTab.webView)
                            .ignoresSafeArea(.keyboard, edges: .bottom)

                        if vm.activeTab.isLoading {
                            ProgressView(value: vm.activeTab.estimatedProgress)
                                .progressViewStyle(.linear)
                                .tint(.blue)
                        }
                    }
                }
            }

            // Layer 2: Bottom Floating Navigation / Compact Pill (Floats above keyboard automatically)
            if !showTabSwitcher {
                VStack {
                    Spacer()

                    if shouldShowCompactPill {
                        compactDomainPill
                            .transition(.scale(scale: 0.78).combined(with: .opacity))
                            .padding(.bottom, 10)
                    } else {
                        expandedBottomBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .padding(.horizontal, 14)
                            .padding(.bottom, 8)
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: shouldShowCompactPill)
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isAddressBarFocused)
            }

            // Layer 3: Tab Switcher (Pic 1)
            if showTabSwitcher {
                TabSwitcherView(vm: vm, isPresented: $showTabSwitcher)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(10)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showAddFavoriteSheet) {
            AddFavoriteSheet(
                title: vm.activeTab.isStartPage ? "" : vm.activeTab.title,
                url: vm.activeTab.isStartPage ? "" : vm.activeTab.urlString
            ) { title, url in
                vm.addFavorite(title: title, url: url)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = URL(string: vm.activeTab.urlString) {
                ShareSheet(items: [url])
            }
        }
    }

    // MARK: Compact Cropped Domain Pill (Pic 3)
    private var compactDomainPill: some View {
        Button {
            // Acts ONLY when user explicitly taps the pill
            vm.activeTab.isScrolledCompact = false
            addressText = vm.activeTab.urlString
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                isAddressBarFocused = true
            }
        } label: {
            Text(vm.activeTab.displayHost.isEmpty ? "Search" : vm.activeTab.displayHost)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(height: 36)
                .liquidGlassCapsule(darkTint: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: Full Floating Liquid Glass Bottom Bar (Pic 2)
    private var expandedBottomBar: some View {
        HStack(spacing: 10) {
            if !isAddressBarFocused {
                // Left Circular Glass Back Button
                Button {
                    vm.activeTab.goBackOrHome()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(vm.activeTab.isStartPage ? .white.opacity(0.35) : .white)
                        .frame(width: 48, height: 48)
                        .liquidGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }
                .disabled(vm.activeTab.isStartPage)
            }

            // Center Floating Glass Address / Search Pill
            HStack(spacing: 8) {
                if isAddressBarFocused {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))

                    AddressTextField(
                        text: $addressText,
                        isFocused: $isAddressBarFocused,
                        placeholder: "Search or enter website name",
                        onCommit: { submitAddressBar() }
                    )
                    .frame(height: 36)
                } else {
                    if vm.activeTab.isStartPage {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))

                        Text("Search or enter website name")
                            .font(.system(size: 16))
                            .foregroundColor(.white.opacity(0.65))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        // Page Menu (•••) inside left of pill for Home, Forward, Favorites, Dark Mode, Desktop Mode
                        pageOptionsMenu

                        Text(vm.activeTab.displayHost.isEmpty ? vm.activeTab.urlString : vm.activeTab.displayHost)
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .center)

                        Button {
                            if vm.activeTab.isLoading {
                                vm.activeTab.webView.stopLoading()
                            } else {
                                vm.activeTab.webView.reload()
                            }
                        } label: {
                            Image(systemName: vm.activeTab.isLoading ? "xmark" : "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white.opacity(0.9))
                                .frame(width: 28, height: 28)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .liquidGlassCapsule(darkTint: !vm.activeTab.isStartPage || isAddressBarFocused)
            .contentShape(Capsule())
            .onTapGesture {
                if !isAddressBarFocused {
                    addressText = vm.activeTab.isStartPage ? "" : vm.activeTab.urlString
                    isAddressBarFocused = true
                }
            }

            if isAddressBarFocused {
                Button {
                    isAddressBarFocused = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 48, height: 48)
                        .liquidGlassCircle(darkTint: true)
                }
            } else {
                // Right Circular Glass Tabs Switcher Button (Pic 2)
                Button {
                    vm.activeTab.captureSnapshot()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                        showTabSwitcher = true
                    }
                } label: {
                    ZStack {
                        Image(systemName: "square.on.square")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white)
                        if vm.currentTabs.count > 1 {
                            Text("\(vm.currentTabs.count)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .offset(x: 2, y: 2)
                        }
                    }
                    .frame(width: 48, height: 48)
                    .liquidGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }
            }
        }
    }

    // MARK: Page Options Menu (Quick Access to All Browser Features)
    private var pageOptionsMenu: some View {
        Menu {
            Button {
                vm.activeTab.goHome()
                vm.startPageSection = .favorites
            } label: {
                Label("Start Page / Home", systemImage: "house")
            }

            if vm.activeTab.canGoForward {
                Button {
                    vm.activeTab.webView.goForward()
                } label: {
                    Label("Forward", systemImage: "chevron.right")
                }
            }

            Divider()

            Button {
                showAddFavoriteSheet = true
            } label: {
                Label("Add to Favorites", systemImage: "star")
            }

            Button {
                vm.addToReadingList(title: vm.activeTab.title, url: vm.activeTab.urlString)
            } label: {
                Label("Add to Reading List", systemImage: "eyeglasses")
            }

            Button {
                vm.activeTab.goHome()
                vm.startPageSection = .history
            } label: {
                Label("History", systemImage: "clock")
            }

            Divider()

            Toggle(isOn: $vm.adaptiveDarkMode) {
                Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled")
            }

            Toggle(isOn: $vm.desktopMode) {
                Label("Request Desktop Website", systemImage: "desktopcomputer")
            }

            Button {
                showShareSheet = true
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 28, height: 28)
        }
    }

    // MARK: Navigation Helpers
    private func openURL(_ url: String) {
        isAddressBarFocused = false
        vm.activeTab.loadInput(url)
    }

    private func submitAddressBar() {
        let query = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        isAddressBarFocused = false
        guard !query.isEmpty else { return }
        vm.activeTab.loadInput(query)
    }
}
