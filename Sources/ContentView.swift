import SwiftUI
import WebKit
import Combine
import UIKit
import AVKit
import AVFoundation
import Network
import UniformTypeIdentifiers

// MARK: - Data Models

struct AvengerFavorite: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var colorHex: String
}

struct AvengerHistoryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var date: Date
}

struct AvengerReadingItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var addedDate: Date
}

struct AvengerDetectedVideo: Identifiable, Hashable {
    let id = UUID()
    var title: String
    var url: String
    var qualityLabel: String
    var format: String // "MP4", "HLS", "WEBM"
    var referer: String
    var sortScore: Int
    var estimatedBytes: Int64?
    var durationSeconds: Double = 0
    var isLikelyAd: Bool = false
}

enum AvengerDownloadStatus: String, Codable {
    case downloading
    case paused
    case waitingForNetwork
    case merging
    case completed
    case failed
    case cancelled
}

struct AvengerDownloadTaskItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var qualityLabel: String
    var sourceURL: String
    var refererURL: String
    var format: String
    var localFileName: String
    var status: AvengerDownloadStatus
    var progress: Double
    var downloadedBytes: Int64
    var totalBytes: Int64
    var speedBytesPerSec: Double
    var statusNote: String?
    var errorMessage: String?
    var useTurboMode: Bool
    var createdAt: Date = Date()
}

struct AvengerExportURL: Identifiable {
    let id = UUID()
    let url: URL
}

enum AvengerStartSection: Int, CaseIterable {
    case favorites = 0
    case bookmarks = 1
    case readingList = 2
    case history = 3
    case downloads = 4

    var iconName: String {
        switch self {
        case .favorites: return "square.grid.3x3.fill"
        case .bookmarks: return "book"
        case .readingList: return "eyeglasses"
        case .history: return "clock"
        case .downloads: return "arrow.down.circle"
        }
    }

    var title: String {
        switch self {
        case .favorites: return "Start Page"
        case .bookmarks: return "Bookmarks"
        case .readingList: return "Reading List"
        case .history: return "History"
        case .downloads: return "Downloads"
        }
    }
}

// MARK: - Formatting & Color Helpers

private func avengerFormatBytes(_ bytes: Int64) -> String {
    guard bytes > 0 else { return "0 KB" }
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}

private func avengerFormatSpeed(_ bytesPerSec: Double) -> String {
    guard bytesPerSec > 0 else { return "Connecting..." }
    return "\(avengerFormatBytes(Int64(bytesPerSec)))/s"
}

private func avengerFormatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 1 else { return "" }
    let total = Int(seconds)
    let hrs = total / 3600
    let mins = (total % 3600) / 60
    let secs = total % 60
    if hrs > 0 {
        return String(format: "%d:%02d:%02d", hrs, mins, secs)
    }
    return String(format: "%d:%02d", mins, secs)
}

private extension Color {
    init(avengerHex hex: String) {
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

private struct AvengerLiquidGlassCapsule: ViewModifier {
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

private struct AvengerLiquidGlassCircle: ViewModifier {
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

private extension View {
    func avengerGlassCapsule(darkTint: Bool = false) -> some View {
        modifier(AvengerLiquidGlassCapsule(darkTint: darkTint))
    }

    func avengerGlassCircle(darkTint: Bool = false) -> some View {
        modifier(AvengerLiquidGlassCircle(darkTint: darkTint))
    }
}

// MARK: - Keyboard Observer (Detects Webpage Form Input)

final class AvengerKeyboardObserver: ObservableObject {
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

// MARK: - Native WebKit Ad Blocker & 100% Pop-Up Blocker Engine

private final class AvengerAdBlockerEngine {
    static let shared = AvengerAdBlockerEngine()

    private(set) var compiledRuleList: WKContentRuleList?
    private var isCompiling = false
    private var completionWaiters: [(WKContentRuleList?) -> Void] = []

    static let adDomains: [String] = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com",
        "pagead2.googlesyndication.com", "imasdk.googleapis.com", "adservice.google.com",
        "exoclick.com", "exosrv.com", "realsrv.com", "magsrv.com", "syndication.realsrv.com",
        "juicyads.com", "trafficjunky.net", "trafficjunky.com", "trafficfactory.biz", "trafficstars.com",
        "popads.net", "popcash.net", "adsterra.com", "highperformanceformat.com", "profitableratecpm.com",
        "hilltopads.net", "hilltopads.com", "propellerads.com", "monetag.com", "clickadu.com",
        "galaksion.com", "taboola.com", "outbrain.com", "mgid.com", "adnxs.com", "criteo.com",
        "criteo.net", "pubmatic.com", "rubiconproject.com", "openx.net", "casalemedia.com",
        "amazon-adsystem.com", "moatads.com", "scorecardresearch.com", "zedo.com", "revcontent.com",
        "adroll.com", "serving-sys.com", "2mdn.net", "adform.net", "smartadserver.com",
        "spotxchange.com", "springserve.com", "vidoomy.com", "vidazoo.com", "aniview.com",
        "teads.tv", "tsyndicate.com", "tsdtocl.com", "a-ads.com", "ad-maven.com", "admaven.com",
        "adspyglass.com", "ero-advertising.com", "plugrush.com", "twinrdsrv.com", "dtscout.com",
        "onclickalgo.com", "onclkds.com", "acscdn.com", "alwingulla.com", "pushame.com",
        "pushub.net", "adskeeper.co.uk", "adskeeper.com", "bidvertiser.com", "infolinks.com",
        "media.net", "sharethrough.com", "indexww.com", "adsrvr.org", "quantserve.com",
        "tapad.com", "yieldmo.com", "3lift.com", "lijit.com", "undertone.com", "adition.com",
        "betrad.com", "doubleverify.com", "adsafeprotected.com", "omtrdc.net", "richaudience.com",
        "betterbannerscloud.com", "bidgear.com", "popunder.net", "clickadilla.com", "onclickperformance.com",
        "supertop.co", "dolohen.com", "wpadmngr.com", "go.oclasrv.com", "go.onclasrv.com"
    ]

    static let adURLPatterns: [String] = [
        "/pagead/", "/api/stats/ads", "/ptracking", "/get_midroll_info",
        "/vast", "/vpaid", "/adserver/", "/popunder", "/afu.php", "/redirect.php",
        "ad_type=", "adformat=", "ad_tag", "preroll"
    ]

    static func isAdOrPopupURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let abs = url.absoluteString.lowercased()
        for domain in adDomains {
            if host == domain || host.hasSuffix("." + domain) {
                return true
            }
        }
        for pat in adURLPatterns {
            if abs.contains(pat) {
                return true
            }
        }
        return false
    }

    func prepareRuleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let existing = compiledRuleList {
            completion(existing)
            return
        }
        completionWaiters.append(completion)
        guard !isCompiling else { return }
        isCompiling = true

        let json = Self.buildContentRuleJSON()
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "avenger_adblock_rules_v4",
            encodedContentRuleList: json
        ) { [weak self] list, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.compiledRuleList = list
                self.isCompiling = false
                let waiters = self.completionWaiters
                self.completionWaiters.removeAll()
                waiters.forEach { $0(list) }
            }
        }
    }

    private static func buildContentRuleJSON() -> String {
        var rules: [[String: Any]] = []

        // Block known third-party ad, tracker, pop-under, and video-ad domains
        for domain in adDomains {
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            rules.append([
                "trigger": [
                    "url-filter": "^https?://([^/]+\\.)?\(escaped)/",
                    "load-type": ["third-party"]
                ],
                "action": ["type": "block"]
            ])
        }

        // Block YouTube ad endpoints natively
        let ytAdFilters = [
            "^https?://([^/]+\\.)?youtube\\.com/pagead/",
            "^https?://([^/]+\\.)?youtube\\.com/api/stats/ads",
            "^https?://([^/]+\\.)?youtube\\.com/ptracking",
            "^https?://([^/]+\\.)?youtube\\.com/get_midroll_info",
            "^https?://([^/]+\\.)?youtube\\.com/youtubei/v1/log_event",
            "^https?://([^/]+\\.)?googlevideo\\.com/.*[&?]oad="
        ]
        for filter in ytAdFilters {
            rules.append([
                "trigger": ["url-filter": filter],
                "action": ["type": "block"]
            ])
        }

        // Cosmetic CSS hiding for banner/overlay ads on every website + YouTube
        let cosmeticSelector = [
            "ins.adsbygoogle",
            ".adsbygoogle",
            "iframe[src*='doubleclick']",
            "iframe[src*='googlesyndication']",
            "iframe[src*='exoclick']",
            "iframe[src*='juicyads']",
            "iframe[src*='adsterra']",
            "iframe[src*='trafficjunky']",
            "iframe[src*='popads']",
            "iframe[src*='magsrv']",
            "iframe[src*='realsrv']",
            ".ytp-ad-overlay-container",
            ".ytp-ad-text-overlay",
            "ytd-ad-slot-renderer",
            "ytd-in-feed-ad-layout-renderer",
            "ytd-banner-promo-renderer",
            "ytd-promoted-sparkles-web-renderer",
            "ytd-display-ad-renderer",
            "ytd-companion-slot-renderer",
            "ytd-action-companion-ad-renderer",
            "#player-ads",
            "#masthead-ad",
            "ytm-promoted-sparkles-web-renderer",
            "[id^='google_ads_iframe']",
            "[id^='div-gpt-ad']",
            ".taboola-container",
            "#taboola-below-article-thumbnails",
            ".OUTBRAIN",
            ".mgbox"
        ].joined(separator: ", ")

        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": [
                "type": "css-display-none",
                "selector": cosmeticSelector
            ]
        ])

        if let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "[]"
    }
}

// MARK: - JavaScript Ad Blocker, 100% Pop-Up Blocker & Universal Fullscreen Video Scripts

private enum AvengerProtectionScripts {
    /// 100% Pop-Up, Pop-Under & Invisible Click-Hijack Blocker
    static let popUpBlockerJS = #"""
    (function() {
        if (window.__avengerPopUpBlockApplied) return;
        window.__avengerPopUpBlockApplied = true;

        var adHosts = [
            'doubleclick', 'googlesyndication', 'exoclick', 'exosrv', 'realsrv', 'magsrv',
            'juicyads', 'trafficjunky', 'trafficfactory', 'trafficstars', 'popads', 'popcash',
            'adsterra', 'highperformanceformat', 'profitableratecpm', 'hilltopads', 'propellerads',
            'monetag', 'clickadu', 'galaksion', 'admaven', 'ad-maven', 'adspyglass', 'plugrush',
            'tsyndicate', 'tsdtocl', 'onclickalgo', 'onclkds', 'acscdn', 'alwingulla', 'clickadilla',
            'wpadmngr', 'dolohen', 'oclasrv', 'onclasrv', 'bet365', '1xbet', 'chaturbate'
        ];

        function isAdUrl(u) {
            if (!u) return false;
            var s = String(u).toLowerCase();
            for (var i = 0; i < adHosts.length; i++) {
                if (s.indexOf(adHosts[i]) !== -1) return true;
            }
            return false;
        }

        function notifyBlocked(kind, detail) {
            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.avengerVideo) {
                    window.webkit.messageHandlers.avengerVideo.postMessage({
                        type: kind,
                        detail: String(detail || '')
                    });
                }
            } catch (e) {}
        }

        // 1. Completely block window.open() at 100% level (returns harmless stub so page JS never breaks)
        var fakeWin = {
            closed: false,
            close: function() { this.closed = true; },
            focus: function() {},
            blur: function() {},
            postMessage: function() {},
            location: { href: 'about:blank', replace: function() {}, assign: function() {} },
            document: { open: function() {}, write: function() {}, writeln: function() {}, close: function() {} }
        };
        try {
            Object.defineProperty(window, 'open', {
                value: function(url) {
                    notifyBlocked('blockedPopup', url || 'window.open');
                    return fakeWin;
                },
                writable: false,
                configurable: false
            });
        } catch (e) {
            window.open = function(url) {
                notifyBlocked('blockedPopup', url || 'window.open');
                return fakeWin;
            };
        }

        // 2. Block synthetic anchor pop-unders created by scripts (a.target='_blank'; a.click())
        var origAnchorClick = HTMLAnchorElement.prototype.click;
        HTMLAnchorElement.prototype.click = function() {
            var href = this.href || '';
            var target = (this.target || '').toLowerCase();
            if (target === '_blank' || isAdUrl(href)) {
                notifyBlocked('blockedPopup', href || 'synthetic-popup');
                return;
            }
            return origAnchorClick.apply(this, arguments);
        };

        // 3. Intercept click events on target="_blank" popups & ad links
        document.addEventListener('click', function(e) {
            try {
                var el = e.target;
                while (el && el !== document) {
                    if (el.tagName === 'A') {
                        var href = el.href || '';
                        var target = (el.target || '').toLowerCase();
                        var sameHost = false;
                        try {
                            sameHost = (new URL(href, window.location.href).hostname === window.location.hostname);
                        } catch (_) {}
                        if (isAdUrl(href) || (target === '_blank' && !sameHost)) {
                            e.preventDefault();
                            e.stopImmediatePropagation();
                            notifyBlocked('blockedPopup', href);
                            return false;
                        } else if (target === '_blank' && sameHost) {
                            // Keep same-site links inside current tab instead of spawning popups
                            el.removeAttribute('target');
                        }
                    }
                    el = el.parentElement;
                }
            } catch (_) {}
        }, true);

        // 4. Destroy invisible click-hijack overlays placed on top of video players
        function nukeClickOverlays() {
            try {
                var nodes = document.querySelectorAll('div, a, ins, iframe');
                var vw = window.innerWidth || 1280;
                var vh = window.innerHeight || 720;
                for (var i = 0; i < nodes.length; i++) {
                    var n = nodes[i];
                    if (n.id && n.id.indexOf('__avenger') === 0) continue;
                    var style = window.getComputedStyle(n);
                    var pos = style.position;
                    var z = parseInt(style.zIndex, 10) || 0;
                    if ((pos === 'fixed' || pos === 'absolute') && z >= 999) {
                        var rect = n.getBoundingClientRect();
                        var coversBig = (rect.width >= vw * 0.5 && rect.height >= vh * 0.5);
                        var isTransparent = (parseFloat(style.opacity) <= 0.08) ||
                                            (style.backgroundColor === 'rgba(0, 0, 0, 0)' && n.children.length === 0 && (n.innerText || '').trim() === '');
                        if (coversBig && isTransparent && !n.querySelector('video')) {
                            n.remove();
                            notifyBlocked('blockedPopup', 'invisible-overlay');
                        }
                    }
                }
            } catch (_) {}
        }

        setInterval(nukeClickOverlays, 1500);
        document.addEventListener('DOMContentLoaded', nukeClickOverlays, { once: true });
    })();
    """#

    /// Universal Ad Blocker + YouTube Video/Banner Ad Blocker
    static let adBlockerJS = #"""
    (function() {
        if (window.__avengerAdBlockApplied) return;
        window.__avengerAdBlockApplied = true;

        var adKeywords = [
            'doubleclick', 'googlesyndication', 'googleadservices', 'adservice',
            'exoclick', 'exosrv', 'realsrv', 'magsrv', 'juicyads', 'trafficjunky',
            'trafficfactory', 'trafficstars', 'popads', 'popcash', 'adsterra',
            'highperformanceformat', 'profitableratecpm', 'hilltopads', 'propellerads',
            'monetag', 'clickadu', 'galaksion', 'taboola', 'outbrain', 'mgid',
            'adnxs', 'criteo', 'pubmatic', 'openx', 'amazon-adsystem', 'moatads',
            'revcontent', '2mdn.net', 'spotxchange', 'springserve', 'vidoomy',
            'vidazoo', 'aniview', 'teads.tv', 'tsyndicate', 'ad-maven', 'admaven',
            'adspyglass', 'plugrush', 'onclickalgo', 'onclkds', 'clickadilla',
            '/pagead/', '/vast', '/vpaid', 'imasdk.googleapis.com'
        ];

        function isAdEndpoint(url) {
            if (!url || typeof url !== 'string') return false;
            var lower = url.toLowerCase();
            for (
