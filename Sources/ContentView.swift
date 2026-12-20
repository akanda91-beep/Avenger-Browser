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
    var format: String
    var referer: String
    var sortScore: Int
    var estimatedBytes: Int64?
    var durationSeconds: Double = 0
    var isLikelyAd: Bool = false
}

enum AvengerDownloadStatus: String, Codable {
    case downloading, paused, waitingForNetwork, merging, completed, failed, cancelled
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
    case favorites = 0, bookmarks, readingList, history, downloads

    var iconName: String {
        switch self {
        case .favorites: return "square.grid.3x3.fill"
        case .bookmarks: return "book"
        case .readingList: return "eyeglasses"
        case .history: return "clock"
        case .downloads: return "arrow.down.circle"
        }
    }
}

// MARK: - Formatting & Styling Helpers

private func avengerFormatBytes(_ bytes: Int64) -> String {
    guard bytes > 0 else { return "0 KB" }
    let f = ByteCountFormatter()
    f.allowedUnits = [.useKB, .useMB, .useGB]
    f.countStyle = .file
    return f.string(fromByteCount: bytes)
}

private func avengerFormatSpeed(_ bps: Double) -> String {
    bps > 0 ? "\(avengerFormatBytes(Int64(bps)))/s" : "Connecting..."
}

private func avengerFormatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 1 else { return "" }
    let total = Int(seconds)
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

private extension Color {
    init(avengerHex hex: String) {
        let c = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: c).scanHexInt64(&v)
        let r = c.count == 6 ? Double((v >> 16) & 0xFF) / 255.0 : 0.35
        let g = c.count == 6 ? Double((v >> 8) & 0xFF) / 255.0 : 0.39
        let b = c.count == 6 ? Double(v & 0xFF) / 255.0 : 0.47
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}

private struct AvengerGlassCapsule: ViewModifier {
    var darkTint = false
    func body(content: Content) -> some View {
        content
            .background(ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(darkTint ? Color.black.opacity(0.34) : Color.white.opacity(0.08))
            })
            .overlay(Capsule().strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.12), Color.white.opacity(0.25)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9
            ))
            .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 5)
    }
}

private struct AvengerGlassCircle: ViewModifier {
    var darkTint = false
    func body(content: Content) -> some View {
        content
            .background(ZStack {
                Circle().fill(.ultraThinMaterial)
                Circle().fill(darkTint ? Color.black.opacity(0.32) : Color.white.opacity(0.08))
            })
            .overlay(Circle().strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.12), Color.white.opacity(0.25)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9
            ))
            .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 4)
    }
}

private extension View {
    func avengerGlassCapsule(darkTint: Bool = false) -> some View { modifier(AvengerGlassCapsule(darkTint: darkTint)) }
    func avengerGlassCircle(darkTint: Bool = false) -> some View { modifier(AvengerGlassCircle(darkTint: darkTint)) }
}

// MARK: - Keyboard Observer

final class AvengerKeyboardObserver: ObservableObject {
    @Published var isVisible = false
    private var cancellables = Set<AnyCancellable>()

    init() {
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self?.isVisible = true } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self?.isVisible = false } }
            .store(in: &cancellables)
    }
}

// MARK: - Native WebKit Ad & Pop-Up Blocker Engine

private final class AvengerAdBlockerEngine {
    static let shared = AvengerAdBlockerEngine()
    private var compiledRuleList: WKContentRuleList?
    private var pendingCallbacks: [(WKContentRuleList?) -> Void] = []
    private var isCompiling = false

    static let blockedDomains: [String] = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "pagead2.googlesyndication.com", "tpc.googlesyndication.com", "google-analytics.com",
        "googletagmanager.com", "adnxs.com", "adsrvr.org", "rubiconproject.com", "pubmatic.com",
        "openx.net", "criteo.com", "criteo.net", "outbrain.com", "taboola.com", "mgid.com",
        "revcontent.com", "amazon-adsystem.com", "moatads.com", "scorecardresearch.com",
        "exoclick.com", "exosrv.com", "realsrv.com", "magsrv.com", "juicyads.com",
        "trafficjunky.net", "trafficjunky.com", "trafficfactory.biz", "trafficstars.com",
        "adsterra.com", "highperformanceformat.com", "profitablegatecpm.com", "effectivegatecpm.com",
        "popads.net", "popcash.net", "propellerads.com", "onclickads.net", "hilltopads.net",
        "hilltopads.com", "adcash.com", "acscdn.com", "adspyglass.com", "clickadu.com",
        "ero-advertising.com", "plugrush.com", "chaturbate.com/in/", "stripchat.com/signup",
        "bongacams.com/track", "pushame.com", "pushwhy.com", "monetag.com", "alwingulla.com",
        "tsyndicate.com", "betteradsystem.com", "a-ads.com", "bidvertiser.com", "zeroredirect.com"
    ]

    static func isAdOrPopupURL(_ url: URL) -> Bool {
        let abs = url.absoluteString.lowercased()
        let host = (url.host ?? "").lowercased()
        for domain in blockedDomains {
            if domain.contains("/") {
                if abs.contains(domain) { return true }
            } else if host == domain || host.hasSuffix("." + domain) {
                return true
            }
        }
        let suspiciousTokens = ["/pagead/", "/ptracking", "ad_type=", "adunit", "popunder", "clickunder", "preroll", "vast.xml"]
        return suspiciousTokens.contains { abs.contains($0) }
    }

    func prepareRuleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let list = compiledRuleList {
            completion(list)
            return
        }
        pendingCallbacks.append(completion)
        guard !isCompiling else { return }
        isCompiling = true

        var rules: [[String: Any]] = []
        for domain in Self.blockedDomains where !domain.contains("/") {
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            rules.append([
                "trigger": ["url-filter": "^https?://([^/]+\\.)?\(escaped)/.*", "load-type": ["third-party"]],
                "action": ["type": "block"]
            ])
        }
        let extraFilters = [
            "^https?://.*youtube\\.com/api/stats/ads.*",
            "^https?://.*youtube\\.com/pagead/.*",
            "^https?://.*youtube\\.com/ptracking.*",
            "^https?://.*youtube\\.com/get_midroll_info.*",
            "^https?://.*\\.doubleclick\\.net/.*",
            "^https?://.*googlesyndication\\.com/.*",
            "^https?://.*(popunder|clickunder|adserver|adsystem|vast\\.xml).*"
        ]
        for f in extraFilters {
            rules.append(["trigger": ["url-filter": f], "action": ["type": "block"]])
        }

        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": [
                "type": "css-display-none",
                "selector": ".adsbygoogle, ins.adsbygoogle, iframe[src*='doubleclick'], iframe[src*='googlesyndication'], iframe[src*='exoclick'], iframe[src*='juicyads'], iframe[src*='adsterra'], iframe[src*='popads'], [id^='google_ads_'], .ytp-ad-module, .ytp-ad-overlay-container, ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, ytd-display-ad-renderer, #player-ads, #masthead-ad, .ad-banner, .ad-wrapper, .video-ads, .vast-blocker"
            ]
        ])

        guard let data = try? JSONSerialization.data(withJSONObject: rules),
              let json = String(data: data, encoding: .utf8) else {
            finishCompile(nil)
            return
        }

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "AvengerAdBlockRulesV3",
            encodedContentRuleList: json
        ) { [weak self] list, _ in
            self?.finishCompile(list)
        }
    }

    private func finishCompile(_ list: WKContentRuleList?) {
        DispatchQueue.main.async {
            self.compiledRuleList = list
            self.isCompiling = false
            let cbs = self.pendingCallbacks
            self.pendingCallbacks.removeAll()
            cbs.forEach { $0(list) }
        }
    }
}

// MARK: - Protection & Full-Screen Bridge Scripts

private enum AvengerProtectionScripts {
    static let popUpBlockerJS = #"""
    (function() {
        if (window.__avengerPopUpBlockerReady) return;
        window.__avengerPopUpBlockerReady = true;

        function notifyPopup(detail) {
            try {
                window.webkit.messageHandlers.avengerVideo.postMessage({ type: 'blockedPopup', detail: String(detail || 'Pop-up') });
            } catch (e) {}
        }

        try {
            window.open = function(url) {
                notifyPopup(url || 'window.open');
                return { closed: true, focus: function(){}, blur: function(){}, close: function(){}, location: { href: '' } };
            };
        } catch (e) {}

        document.addEventListener('click', function(e) {
            try {
                var el = e.target;
                while (el && el.tagName !== 'A') el = el.parentElement;
                if (el && el.tagName === 'A') {
                    var href = (el.getAttribute('href') || '').toLowerCase();
                    var target = (el.getAttribute('target') || '').toLowerCase();
                    var isCrossHost = false;
                    try {
                        var u = new URL(el.href, window.location.href);
                        isCrossHost = (u.hostname && u.hostname !== window.location.hostname);
                    } catch (err) {}

                    var cs = window.getComputedStyle(el);
                    var r = el.getBoundingClientRect();
                    var isOverlayTrap = (cs.position === 'fixed' || cs.position === 'absolute') &&
                        (r.width >= window.innerWidth * 0.7 && r.height >= window.innerHeight * 0.5) &&
                        (parseFloat(cs.opacity) < 0.15 || cs.backgroundColor === 'rgba(0, 0, 0, 0)' || cs.backgroundColor === 'transparent');

                    if (isOverlayTrap && isCrossHost) {
                        e.preventDefault();
                        e.stopImmediatePropagation();
                        el.remove();
                        notifyPopup(el.href);
                        return;
                    }

                    if (target === '_blank' || target === '_new') {
                        e.preventDefault();
                        e.stopImmediatePropagation();
                        if (!isCrossHost && href && !href.startsWith('javascript:')) {
                            window.location.href = el.href;
                        } else {
                            notifyPopup(el.href || 'New tab pop-up');
                        }
                    }
                }
            } catch (err) {}
        }, true);

        function stripOverlayTraps() {
            try {
                var nodes = document.querySelectorAll('a[target="_blank"], div[style*="z-index"], iframe[style*="opacity: 0"]');
                nodes.forEach(function(n) {
                    if (n.id && n.id.indexOf('__avenger') === 0) return;
                    if (n.querySelector && n.querySelector('video')) return;
                    var cs = window.getComputedStyle(n);
                    var r = n.getBoundingClientRect();
                    var z = parseInt(cs.zIndex, 10) || 0;
                    if (z >= 9999 && (cs.position === 'fixed' || cs.position === 'absolute') &&
                        r.width >= window.innerWidth * 0.65 && r.height >= window.innerHeight * 0.4 &&
                        (parseFloat(cs.opacity) <= 0.05 || cs.backgroundColor === 'rgba(0, 0, 0, 0)')) {
                        n.remove();
                        notifyPopup('Overlay trap');
                    }
                });
            } catch (e) {}
        }
        setInterval(stripOverlayTraps, 1400);
    })();
    """#

    static let adBlockerJS = #"""
    (function() {
        if (window.__avengerAdBlockerReady) return;
        window.__avengerAdBlockerReady = true;

        function notifyAd() {
            try { window.webkit.messageHandlers.avengerVideo.postMessage({ type: 'blockedAd' }); } catch (e) {}
        }

        var css = document.createElement('style');
        css.id = '__avenger_adblock_css';
        css.textContent = [
            '.adsbygoogle, ins.adsbygoogle, [id^="google_ads_"], [id*="ad-container"], [class*="ad-banner"],',
            '.ytp-ad-module, .ytp-ad-overlay-container, .ytp-ad-image-overlay, .ytp-ad-text-overlay,',
            'ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, ytd-display-ad-renderer,',
            'ytd-banner-promo-renderer, #masthead-ad, #player-ads, .video-ads, .vast-blocker,',
            'iframe[src*="doubleclick"], iframe[src*="googlesyndication"], iframe[src*="exoclick"],',
            'iframe[src*="juicyads"], iframe[src*="adsterra"], iframe[src*="popads"], iframe[src*="trafficjunky"]',
            '{ display: none !important; visibility: hidden !important; pointer-events: none !important; height: 0 !important; }'
        ].join(' ');
        (document.head || document.documentElement).appendChild(css);

        function neutralizeAds() {
            try {
                var skipSelectors = [
                    '.ytp-ad-skip-button', '.ytp-ad-skip-button-modern', '.ytp-skip-ad-button',
                    'button[class*="skip-ad"]', '[class*="vast-skip"]', '.videoAdUiSkipButton'
                ];
                skipSelectors.forEach(function(sel) {
                    document.querySelectorAll(sel).forEach(function(btn) {
                        if (btn && btn.offsetParent !== null) {
                            btn.click();
                            notifyAd();
                        }
                    });
                });

                var ytPlayer = document.querySelector('.html5-video-player.ad-showing, .html5-video-player.ad-interrupting');
                if (ytPlayer) {
                    var v = ytPlayer.querySelector('video');
                    if (v) {
                        v.muted = true;
                        if (isFinite(v.duration) && v.duration > 0) {
                            v.currentTime = v.duration;
                        } else {
                            v.playbackRate = 16.0;
                        }
                        notifyAd();
                    }
                }

                var ytModal = document.querySelector('ytd-enforcement-message-view-model');
                if (ytModal) {
                    var dialog = ytModal.closest('tp-yt-paper-dialog');
                    if (dialog) dialog.remove();
                    var mainVid = document.querySelector('video');
                    if (mainVid && mainVid.paused) mainVid.play().catch(function(){});
                }
            } catch (e) {}
        }

        setInterval(neutralizeAds, 500);
        document.addEventListener('DOMContentLoaded', neutralizeAds, { once: true });
    })();
    """#

    static let fullscreenBridgeJS = #"""
    (function() {
        if (window.__avengerFullscreenReady) return;
        window.__avengerFullscreenReady = true;

        function ensureFullscreenAttrs() {
            document.querySelectorAll('video').forEach(function(v) {
                v.setAttribute('playsinline', '');
                v.setAttribute('webkit-playsinline', '');
                v.removeAttribute('disablepictureinpicture');
            });
            document.querySelectorAll('iframe').forEach(function(f) {
                if (!f.hasAttribute('allowfullscreen')) f.setAttribute('allowfullscreen', 'true');
                if (!f.hasAttribute('webkitallowfullscreen')) f.setAttribute('webkitallowfullscreen', 'true');
                var allow = f.getAttribute('allow') || '';
                if (allow.indexOf('fullscreen') === -1) {
                    f.setAttribute('allow', allow ? (allow + '; fullscreen') : 'fullscreen; autoplay; picture-in-picture');
                }
            });
        }

        function findBestVideo() {
            var vids = Array.from(document.querySelectorAll('video'));
            var best = null, maxScore = -1;
            vids.forEach(function(v) {
                var r = v.getBoundingClientRect();
                var area = r.width * r.height;
                var score = area + (!v.paused ? 1000000 : 0);
                if (area > 4000 && score > maxScore) {
                    maxScore = score;
                    best = v;
                }
            });
            return best || vids[0] || null;
        }

        window.__avengerEnterVideoFullscreen = function() {
            var v = findBestVideo();
            if (!v) return;
            try {
                if (typeof v.webkitEnterFullscreen === 'function') {
                    v.webkitEnterFullscreen();
                    return;
                }
            } catch (e) {}
            try {
                if (typeof v.requestFullscreen === 'function') {
                    v.requestFullscreen();
                    return;
                }
            } catch (e) {}
            try {
                if (typeof v.webkitRequestFullscreen === 'function') {
                    v.webkitRequestFullscreen();
                }
            } catch (e) {}
        };

        document.addEventListener('click', function(e) {
            try {
                var target = e.target;
                if (!target || !target.closest) return;
                var fsBtn = target.closest('.ytp-fullscreen-button, button[aria-label*="Full screen" i], button[title*="Full screen" i]');
                if (fsBtn) {
                    var v = findBestVideo();
                    if (v && typeof v.webkitEnterFullscreen === 'function' && !document.fullscreenElement && !document.webkitFullscreenElement) {
                        setTimeout(function() {
                            if (!document.fullscreenElement && !document.webkitFullscreenElement) {
                                try { v.webkitEnterFullscreen(); } catch (err) {}
                            }
                        }, 180);
                    }
                }
            } catch (err) {}
        }, true);

        setInterval(ensureFullscreenAttrs, 1500);
        ensureFullscreenAttrs();
    })();
    """#
}

// MARK: - Full Desktop PC Spoofing Script (Active by Default)

private enum AvengerDesktopSpoof {
    static let desktopPCUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let mobileSafariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    static let spoofJS = #"""
    (function() {
        if (window.__avengerDesktopSpoofApplied) return;
        window.__avengerDesktopSpoofApplied = true;

        var desktopUA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
        var desktopAppVersion = '5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

        function def(obj, prop, val) {
            try { Object.defineProperty(obj, prop, { get: function() { return val; }, configurable: true }); } catch (e) {}
        }

        def(Navigator.prototype, 'userAgent', desktopUA);
        def(Navigator.prototype, 'appVersion', desktopAppVersion);
        def(Navigator.prototype, 'platform', 'Win32');
        def(Navigator.prototype, 'vendor', 'Google Inc.');
        def(Navigator.prototype, 'maxTouchPoints', 0);
        def(Navigator.prototype, 'hardwareConcurrency', 8);
        def(Navigator.prototype, 'deviceMemory', 8);
        def(Navigator.prototype, 'oscpu', 'Windows NT 10.0; Win64; x64');

        def(Navigator.prototype, 'userAgentData', {
            brands: [
                { brand: 'Google Chrome', version: '131' },
                { brand: 'Chromium', version: '131' },
                { brand: 'Not_A Brand', version: '24' }
            ],
            mobile: false,
            platform: 'Windows',
            getHighEntropyValues: function() {
                return Promise.resolve({
                    architecture: 'x86', bitness: '64', mobile: false, model: '',
                    platform: 'Windows', platformVersion: '15.0.0', uaFullVersion: '131.0.6778.205'
                });
            },
            toJSON: function() { return { mobile: false, platform: 'Windows' }; }
        });

        try { if (!window.chrome) Object.defineProperty(window, 'chrome', { value: { runtime: {} }, configurable: true }); } catch (e) {}

        def(Screen.prototype, 'width', 1920);
        def(Screen.prototype, 'height', 1080);
        def(Screen.prototype, 'availWidth', 1920);
        def(Screen.prototype, 'availHeight', 1040);
        def(window, 'outerWidth', 1920);
        def(window, 'outerHeight', 1080);
        def(window, 'orientation', undefined);

        try {
            var origMM = window.matchMedia.bind(window);
            window.matchMedia = function(query) {
                var q = String(query || '').toLowerCase().replace(/\s+/g, '');
                var forced = null;
                if (q.indexOf('pointer:coarse') !== -1 || q.indexOf('hover:none') !== -1) forced = false;
                else if (q.indexOf('pointer:fine') !== -1 || q.indexOf('hover:hover') !== -1) forced = true;
                var mql = origMM(query);
                if (forced === null) return mql;
                return { matches: forced, media: query, onchange: null, addListener: function(){}, removeListener: function(){}, addEventListener: function(){}, removeEventListener: function(){}, dispatchEvent: function(){ return false; } };
            };
        } catch (e) {}

        function enforceViewport() {
            try {
                var head = document.head || document.documentElement;
                if (!head) return;
                var meta = document.querySelector('meta[name="viewport"]');
                var val = 'width=1280, initial-scale=0.31, minimum-scale=0.1, maximum-scale=5.0, user-scalable=yes';
                if (!meta) { meta = document.createElement('meta'); meta.name = 'viewport'; meta.content = val; head.appendChild(meta); }
                else if (meta.content !== val) { meta.setAttribute('content', val); }
            } catch (e) {}
        }
        enforceViewport();
        document.addEventListener('DOMContentLoaded', enforceViewport, { once: true });
    })();
    """#
}

// MARK: - Video Sniffer + Floating Download / Refresh / Fullscreen Controls

private enum AvengerVideoSniffer {
    static let networkHookJS = #"""
    (function() {
        if (window.__avengerVideoSnifferReady) return;
        window.__avengerVideoSnifferReady = true;

        var seen = new Set();
        window.__avengerClearSeen = function() { seen.clear(); };

        var adKeywords = [
            'doubleclick', 'googlesyndication', 'googleadservices', 'exoclick', 'exosrv',
            'juicyads', 'trafficjunky', 'popads', 'popcash', 'adsterra', 'hilltopads',
            'vast', 'vpaid', 'preroll', 'pre-roll', 'midroll', 'adserver', '/ads/', 'sponsor'
        ];

        function isLikelyAdUrl(url, duration) {
            var lower = String(url || '').toLowerCase();
            for (var i = 0; i < adKeywords.length; i++) {
                if (lower.indexOf(adKeywords[i]) !== -1) return true;
            }
            return (duration && duration > 0 && duration < 22);
        }

        function postMsg(payload) {
            try { window.webkit.messageHandlers.avengerVideo.postMessage(payload); } catch (e) {}
        }

        function resolveAbs(url) {
            try { return new URL(url, window.location.href).href; } catch (e) { return url; }
        }

        function guessQuality(lower) {
            if (lower.indexOf('2160') !== -1 || lower.indexOf('4k') !== -1) return '2160p 4K';
            if (lower.indexOf('1440') !== -1) return '1440p QHD';
            if (lower.indexOf('1080') !== -1) return '1080p Full HD';
            if (lower.indexOf('720') !== -1) return '720p HD';
            if (lower.indexOf('480') !== -1) return '480p SD';
            if (lower.indexOf('360') !== -1) return '360p';
            if (lower.indexOf('240') !== -1) return '240p';
            return 'Direct Video';
        }

        function reportStream(url, quality, format, title, size, duration) {
            if (!url || url.indexOf('blob:') === 0 || seen.has(url)) return;
            seen.add(url);
            var dur = (typeof duration === 'number' && isFinite(duration) && duration > 0) ? duration : 0;
            postMsg({
                type: 'stream', url: url, quality: quality || 'Direct Video',
                format: format || 'MP4', title: title || document.title || 'Video',
                referer: window.location.href, size: size || 0, duration: dur,
                isAd: isLikelyAdUrl(url, dur)
            });
        }

        function classifyUrl(rawUrl) {
            if (!rawUrl || typeof rawUrl !== 'string') return null;
            if (rawUrl.indexOf('blob:') === 0 || rawUrl.indexOf('data:') === 0) return null;
            var abs = resolveAbs(rawUrl);
            var lower = abs.toLowerCase();
            if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('format=m3u8') !== -1) return { url: abs, format: 'HLS', quality: 'Auto (HLS)' };
            if (lower.indexOf('.mp4') !== -1 || lower.indexOf('mime=video%2fmp4') !== -1 || lower.indexOf('mime=video/mp4') !== -1) return { url: abs, format: 'MP4', quality: guessQuality(lower) };
            if (lower.indexOf('.webm') !== -1 || lower.indexOf('mime=video%2fwebm') !== -1) return { url: abs, format: 'WEBM', quality: guessQuality(lower) };
            if (lower.indexOf('.mov') !== -1 || lower.indexOf('.m4v') !== -1) return { url: abs, format: 'MP4', quality: guessQuality(lower) };
            return null;
        }

        window.__avengerReportStream = reportStream;
        window.__avengerClassifyUrl = classifyUrl;
        window.__avengerPostMsg = postMsg;

        function inspectYouTubeData(data) {
            try {
                if (!data || !data.streamingData) return;
                var title = (data.videoDetails && data.videoDetails.title) ? data.videoDetails.title : (document.title || 'YouTube Video');
                var dur = (data.videoDetails && data.videoDetails.lengthSeconds) ? parseFloat(data.videoDetails.lengthSeconds) : 0;
                if (data.streamingData.hlsManifestUrl) reportStream(data.streamingData.hlsManifestUrl, 'Auto (HLS)', 'HLS', title, 0, dur);
                (data.streamingData.formats || []).forEach(function(f) {
                    if (f && f.url) reportStream(f.url, (f.qualityLabel || (f.height ? f.height + 'p' : 'MP4')) + ' (Audio+Video)', 'MP4', title, f.contentLength ? parseInt(f.contentLength, 10) : 0, dur);
                });
                (data.streamingData.adaptiveFormats || []).forEach(function(f) {
                    if (f && f.url && f.mimeType && f.mimeType.indexOf('video/mp4') !== -1) {
                        reportStream(f.url, (f.qualityLabel || (f.height ? f.height + 'p' : 'HD')) + ' (Video)', 'MP4', title, f.contentLength ? parseInt(f.contentLength, 10) : 0, dur);
                    }
                });
            } catch (e) {}
        }
        window.__avengerInspectYT = inspectYouTubeData;

        var origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function() {
                var args = arguments;
                try {
                    var reqUrl = (typeof args[0] === 'string') ? args[0] : (args[0] && args[0].url ? args[0].url : '');
                    var match = classifyUrl(reqUrl);
                    if (match) reportStream(match.url, match.quality, match.format, document.title, 0, 0);
                } catch (e) {}
                return origFetch.apply(this, args).then(function(resp) {
                    try {
                        var rUrl = resp.url || '';
                        var ct = (resp.headers && resp.headers.get('content-type')) ? resp.headers.get('content-type').toLowerCase() : '';
                        if (ct.indexOf('mpegurl') !== -1 || rUrl.toLowerCase().indexOf('.m3u8') !== -1) reportStream(rUrl, 'Auto (HLS)', 'HLS', document.title, 0, 0);
                        else if (ct.indexOf('video/') !== -1) reportStream(rUrl, guessQuality(rUrl.toLowerCase()), ct.indexOf('webm') !== -1 ? 'WEBM' : 'MP4', document.title, 0, 0);
                        else if (rUrl.indexOf('/youtubei/v1/player') !== -1) resp.clone().json().then(inspectYouTubeData).catch(function(){});
                    } catch (e) {}
                    return resp;
                });
            };
        }

        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(m, url) {
            this.__avengerUrl = url;
            try { var match = classifyUrl(url); if (match) reportStream(match.url, match.quality, match.format, document.title, 0, 0); } catch (e) {}
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function() {
            this.addEventListener('load', function() {
                try {
                    var url = this.responseURL || this.__avengerUrl || '';
                    var ct = (this.getResponseHeader('content-type') || '').toLowerCase();
                    if (ct.indexOf('mpegurl') !== -1) reportStream(url, 'Auto (HLS)', 'HLS', document.title, 0, 0);
                    else if (ct.indexOf('video/') !== -1) reportStream(url, guessQuality(url.toLowerCase()), 'MP4', document.title, 0, 0);
                    else if (url.indexOf('/youtubei/v1/player') !== -1 && this.responseText) inspectYouTubeData(JSON.parse(this.responseText));
                } catch (e) {}
            });
            return origSend.apply(this, arguments);
        };
    })();
    """#

    static let videoOverlayJS = #"""
    (function() {
        if (window.__avengerOverlayStarted) return;
        window.__avengerOverlayStarted = true;

        var wrapId = '__avenger_floating_dl_wrap';

        function scanDOM() {
            try { if (window.ytInitialPlayerResponse && window.__avengerInspectYT) window.__avengerInspectYT(window.ytInitialPlayerResponse); } catch (e) {}
            try {
                if (window.performance && window.performance.getEntriesByType) {
                    window.performance.getEntriesByType('resource').slice(-40).forEach(function(ent) {
                        if (ent && ent.name && window.__avengerClassifyUrl && window.__avengerReportStream) {
                            var m = window.__avengerClassifyUrl(ent.name);
                            if (m) window.__avengerReportStream(m.url, m.quality, m.format, document.title, 0, 0);
                        }
                    });
                }
            } catch (e) {}

            var videos = Array.from(document.querySelectorAll('video'));
            var primaryVideo = null, maxArea = 0;

            videos.forEach(function(v) {
                try {
                    var dur = (v.duration && isFinite(v.duration)) ? v.duration : 0;
                    var sources = [];
                    if (v.currentSrc) sources.push({ src: v.currentSrc, label: v.videoHeight ? (v.videoHeight + 'p') : '' });
                    if (v.src) sources.push({ src: v.src, label: v.videoHeight ? (v.videoHeight + 'p') : '' });
                    v.querySelectorAll('source').forEach(function(s) {
                        if (s.src) sources.push({ src: s.src, label: s.getAttribute('label') || s.getAttribute('size') || s.getAttribute('data-res') || '' });
                    });
                    sources.forEach(function(item) {
                        if (item.src && item.src.indexOf('blob:') !== 0 && window.__avengerReportStream) {
                            var cls = window.__avengerClassifyUrl ? window.__avengerClassifyUrl(item.src) : null;
                            var fmt = cls ? cls.format : (item.src.toLowerCase().indexOf('.m3u8') !== -1 ? 'HLS' : 'MP4');
                            window.__avengerReportStream(item.src, item.label || (cls ? cls.quality : 'Direct Video'), fmt, document.title, 0, dur);
                        }
                    });
                    var r = v.getBoundingClientRect();
                    var area = r.width * r.height;
                    if (r.width >= 140 && r.height >= 90 && r.bottom > 40 && r.top < window.innerHeight - 40 && area > maxArea) {
                        maxArea = area; primaryVideo = v;
                    }
                } catch (e) {}
            });

            if (window.top === window) updateControls(primaryVideo);
        }

        window.__avengerResetAndRescan = function() {
            if (window.__avengerClearSeen) window.__avengerClearSeen();
            scanDOM();
        };

        function makePillBtn(html, title, isCircle) {
            var b = document.createElement('button');
            b.type = 'button';
            b.title = title;
            b.innerHTML = html;
            b.style.cssText = [
                'display:inline-flex', 'align-items:center', 'justify-content:center',
                isCircle ? 'width:32px;height:32px' : 'padding:6px 13px',
                'border-radius:999px', 'border:1px solid rgba(255,255,255,0.45)',
                'background:rgba(15,23,42,0.82)', 'backdrop-filter:blur(10px)', '-webkit-backdrop-filter:blur(10px)',
                'color:#fff', 'font-family:-apple-system,sans-serif', isCircle ? 'font-size:14px' : 'font-size:13px',
                'font-weight:700', 'box-shadow:0 4px 16px rgba(0,0,0,0.45)', 'cursor:pointer'
            ].join(';');
            return b;
        }

        function ensureControls() {
            var wrap = document.getElementById(wrapId);
            if (wrap) return wrap;
            wrap = document.createElement('div');
            wrap.id = wrapId;
            wrap.style.cssText = 'position:fixed;z-index:2147483647;display:none;align-items:center;gap:6px;user-select:none;';

            var dlBtn = makePillBtn('<span style="font-size:14px;margin-right:4px;">&#8595;</span>Download', 'Download Video', false);
            dlBtn.addEventListener('click', function(e) {
                e.preventDefault(); e.stopPropagation(); scanDOM();
                if (window.__avengerPostMsg) window.__avengerPostMsg({ type: 'openPicker', title: document.title || 'Video' });
            }, true);

            var rfBtn = makePillBtn('&#8635;', 'Refresh active video (skip ad)', true);
            rfBtn.addEventListener('click', function(e) {
                e.preventDefault(); e.stopPropagation();
                rfBtn.innerHTML = '&#10003;';
                if (window.__avengerPostMsg) window.__avengerPostMsg({ type: 'clearStreams' });
                setTimeout(function() {
                    window.__avengerResetAndRescan();
                    setTimeout(function() { rfBtn.innerHTML = '&#8635;'; }, 650);
                }, 120);
            }, true);

            var fsBtn = makePillBtn('&#9974;', 'Full-Screen Video', true);
            fsBtn.addEventListener('click', function(e) {
                e.preventDefault(); e.stopPropagation();
                if (window.__avengerEnterVideoFullscreen) window.__avengerEnterVideoFullscreen();
            }, true);

            wrap.appendChild(dlBtn);
            wrap.appendChild(rfBtn);
            wrap.appendChild(fsBtn);
            (document.body || document.documentElement).appendChild(wrap);
            return wrap;
        }

        function updateControls(video) {
            var wrap = ensureControls();
            if (!video || document.fullscreenElement || document.webkitFullscreenElement) {
                wrap.style.display = 'none';
                return;
            }
            var r = video.getBoundingClientRect();
            var topPos = r.top < 46 ? Math.max(8, r.top + 10) : Math.max(8, r.top - 38);
            var rightPos = Math.max(10, window.innerWidth - r.right + 10);
            wrap.style.top = topPos + 'px';
            wrap.style.right = rightPos + 'px';
            wrap.style.display = 'inline-flex';
        }

        setInterval(scanDOM, 1200);
        window.addEventListener('scroll', scanDOM, { passive: true });
        document.addEventListener('play', scanDOM, true);
        document.addEventListener('loadedmetadata', scanDOM, true);
        scanDOM();
    })();
    """#
}

// MARK: - Adaptive Dark Mode Script

private enum AvengerDarkModeScript {
    static let enableJS = #"""
    (function() {
        if (document.getElementById('avenger-adaptive-dark-style')) return;
        var bg = window.getComputedStyle(document.body || document.documentElement).backgroundColor;
        if (bg && bg !== 'rgba(0, 0, 0, 0)' && bg !== 'transparent') {
            var m = bg.match(/\d+/g);
            if (m && m.length >= 3 && (0.299 * +m[0] + 0.587 * +m[1] + 0.114 * +m[2]) < 120) return;
        }
        var s = document.createElement('style');
        s.id = 'avenger-adaptive-dark-style';
        s.textContent = 'html { filter: invert(0.92) hue-rotate(180deg) !important; background: #121212 !important; } img, video, picture, canvas, iframe, [style*="background-image"] { filter: invert(1) hue-rotate(180deg) !important; }';
        (document.head || document.documentElement).appendChild(s);
    })();
    """#

    static let disableJS = "var el = document.getElementById('avenger-adaptive-dark-style'); if (el) el.remove();"
}

// MARK: - Media Format Validation & MPEG-TS Cleaning

private enum AvengerDetectedContainer { case mp4, mpegTS, webm, invalidHTML, unknown }

private enum AvengerMediaValidator {
    static func inspect(data: Data) -> AvengerDetectedContainer {
        guard data.count >= 12 else { return .unknown }
        let b = [UInt8](data.prefix(512))
        if let ascii = String(bytes: b.prefix(128), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           ascii.hasPrefix("<!doctype") || ascii.hasPrefix("<html") || ascii.hasPrefix("<?xml") || ascii.hasPrefix("{") || ascii.contains("<title>") {
            return .invalidHTML
        }
        if b.count >= 8, let box = String(bytes: b[4..<8], encoding: .ascii), ["ftyp", "moov", "mdat", "styp", "free", "wide"].contains(box) {
            return .mp4
        }
        if b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3 { return .webm }
        if findTSSyncOffset(in: b) != nil { return .mpegTS }
        return .unknown
    }

    static func inspectFile(at url: URL) -> AvengerDetectedContainer {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? fh.close() }
        return inspect(data: (try? fh.read(upToCount: 1024)) ?? Data())
    }

    static func findTSSyncOffset(in b: [UInt8]) -> Int? {
        if b.count >= 377 {
            for i in 0...min(256, b.count - 377) where b[i] == 0x47 && b[i + 188] == 0x47 && b[i + 376] == 0x47 { return i }
        } else if b.count >= 189 {
            for i in 0...min(64, b.count - 189) where b[i] == 0x47 && b[i + 188] == 0x47 { return i }
        } else if b.first == 0x47 { return 0 }
        return nil
    }

    static func cleanSegmentData(_ data: Data) -> Data {
        guard data.count >= 377 else { return data }
        let head = [UInt8](data.prefix(640))
        if head.count >= 8, let box = String(bytes: head[4..<8], encoding: .ascii), ["ftyp", "styp", "moof", "sidx"].contains(box) { return data }
        if let offset = findTSSyncOffset(in: head), offset > 0 { return data.subdata(in: offset..<data.count) }
        return data
    }

    static func isDisallowedContentType(_ mime: String?) -> Bool {
        guard let l = mime?.lowercased(), !l.isEmpty else { return false }
        return l.contains("text/html") || l.contains("application/xhtml") || l.contains("application/json") || l.contains("javascript") || l.contains("text/css")
    }
}

// MARK: - Localhost HTTP HLS Server (Native AVPlayer Playback for Downloaded .ts Files)

private final class AvengerLocalTSServer {
    private let queue = DispatchQueue(label: "avenger.local.ts.server")
    private var listener: NWListener?
    private var fileURL: URL?
    private var fileSize: Int64 = 0

    func start(for fileURL: URL) -> URL? {
        stop()
        self.fileURL = fileURL
        self.fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        guard fileSize > 0, let newListener = try? NWListener(using: .tcp, on: .any) else { return nil }
        self.listener = newListener

        let sem = DispatchSemaphore(value: 0)
        var readyPort: UInt16?
        newListener.stateUpdateHandler = { state in
            switch state {
            case .ready: readyPort = newListener.port?.rawValue; sem.signal()
            case .failed, .cancelled: sem.signal()
            default: break
            }
        }
        newListener.newConnectionHandler = { [weak self] in self?.handle($0) }
        newListener.start(queue: queue)
        _ = sem.wait(timeout: .now() + 1.5)
        guard let port = readyPort else { stop(); return nil }
        return URL(string: "http://127.0.0.1:\(port)/playlist.m3u8")
    }

    func stop() { listener?.cancel(); listener = nil }
    deinit { stop() }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, err in
            guard let self = self, err == nil, let data = data, let text = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let lines = text.components(separatedBy: "\r\n")
            let parts = (lines.first ?? "").split(separator: " ")
            let path = parts.count >= 2 ? String(parts[1]) : "/"
            if path.contains("playlist.m3u8") {
                let m3u8 = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:14400\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:14400.0,\nstream.ts\n#EXT-X-ENDLIST\n"
                let body = Data(m3u8.utf8)
                var resp = Data("HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
                resp.append(body)
                conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
            } else if path.contains("stream.ts") {
                let rangeLine = lines.first(where: { $0.lowercased().hasPrefix("range:") })
                self.sendTS(on: conn, rangeHeader: rangeLine)
            } else {
                conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                          completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    private func sendTS(on conn: NWConnection, rangeHeader: String?) {
        guard let url = fileURL, let handle = try? FileHandle(forReadingFrom: url) else { conn.cancel(); return }
        var start: Int64 = 0, end: Int64 = max(0, fileSize - 1), partial = false
        if let r = rangeHeader, let eq = r.firstIndex(of: "=") {
            let b = r[r.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-", omittingEmptySubsequences: false)
            if b.count == 2 {
                if let s = Int64(b[0]) { start = min(s, max(0, fileSize - 1)); partial = true }
                if let e = Int64(b[1]) { end = min(e, max(0, fileSize - 1)) }
            }
        }
        let len = max(0, end - start + 1)
        let hdr = partial
            ? "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(end)/\(fileSize)\r\nContent-Length: \(len)\r\nConnection: close\r\n\r\n"
            : "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Length: \(len)\r\nConnection: close\r\n\r\n"
        do { try handle.seek(toOffset: UInt64(start)) } catch { try? handle.close(); conn.cancel(); return }
        conn.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] err in
            if err != nil { try? handle.close(); conn.cancel() }
            else { self?.pump(handle: handle, remaining: len, on: conn) }
        })
    }

    private func pump(handle: FileHandle, remaining: Int64, on conn: NWConnection) {
        if remaining <= 0 { try? handle.close(); conn.cancel(); return }
        guard let chunk = try? handle.read(upToCount: Int(min(remaining, 262_144))), !chunk.isEmpty else {
            try? handle.close(); conn.cancel(); return
        }
        let next = remaining - Int64(chunk.count)
        conn.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil || next <= 0 { try? handle.close(); conn.cancel() }
            else { self?.pump(handle: handle, remaining: next, on: conn) }
        })
    }
}

// MARK: - Download Errors & Bypass Profiles

private enum AvengerDownloadError: LocalizedError {
    case httpStatus(Int), invalidMediaResponse(String), invalidPlaylist(String), encryptedStream, noSegments

    var errorDescription: String? {
        switch self {
        case .httpStatus(410): return "Server returned HTTP 410 (Video link expired or blocked). Tap Refresh Link."
        case .httpStatus(403): return "Server returned HTTP 403 (Access blocked). Tap Refresh Link or Resume."
        case .httpStatus(let c): return "Server returned HTTP \(c)"
        case .invalidMediaResponse(let m), .invalidPlaylist(let m): return m
        case .encryptedStream: return "This stream is DRM/AES encrypted and cannot be downloaded directly."
        case .noSegments: return "No downloadable video segments found."
        }
    }

    var isServerBlockOrExpired: Bool {
        switch self {
        case .httpStatus(let c): return [401, 403, 410, 429, 503].contains(c)
        case .invalidMediaResponse: return true
        default: return false
        }
    }
}

private func avengerIsRecoverableNetworkError(_ error: Error) -> Bool {
    let ns = error as NSError
    guard ns.domain == NSURLErrorDomain else { return false }
    return [
        NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
        NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
        NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive, NSURLErrorSecureConnectionFailed
    ].contains(ns.code)
}

private struct AvengerBypassProfile {
    enum RefererMode { case fullPage, rootDomain, none }
    let name: String, userAgent: String, refererMode: RefererMode
    let includeOrigin: Bool, includeSecFetch: Bool, includeCookies: Bool

    static func profiles(primaryUA: String) -> [AvengerBypassProfile] {
        [
            .init(name: "Browser Direct", userAgent: primaryUA, refererMode: .fullPage, includeOrigin: true, includeSecFetch: true, includeCookies: true),
            .init(name: "Origin Bypass", userAgent: primaryUA, refererMode: .rootDomain, includeOrigin: false, includeSecFetch: false, includeCookies: true),
            .init(name: "Mobile UA Bypass", userAgent: AvengerDesktopSpoof.mobileSafariUserAgent, refererMode: .rootDomain, includeOrigin: false, includeSecFetch: false, includeCookies: true),
            .init(name: "Clean Direct Bypass", userAgent: AvengerDesktopSpoof.desktopPCUserAgent, refererMode: .none, includeOrigin: false, includeSecFetch: false, includeCookies: false)
        ]
    }
}

// MARK: - Resumable Streaming & Optional Turbo 4x Downloaders

private final class AvengerStreamingDownloader: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var partialFileURL: URL?, fileHandle: FileHandle?, session: URLSession?
    private var existingOffset: Int64 = 0, writtenBytes: Int64 = 0, totalExpected: Int64 = 0, lastReportedBytes: Int64 = 0
    private var lastUpdateTime = Date(), validatedInitial = false, didFinish = false
    private var customError: Error?, onProgress: ((Int64, Int64, Double) -> Void)?
    private var continuation: CheckedContinuation<Void, Error>?

    func stream(request baseRequest: URLRequest, to partialURL: URL, onProgress: @escaping (Int64, Int64, Double) -> Void) async throws {
        self.partialFileURL = partialURL
        self.onProgress = onProgress
        self.didFinish = false; self.customError = nil
        let currentSize = (try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? Int64) ?? 0
        self.existingOffset = currentSize; self.writtenBytes = currentSize
        self.lastReportedBytes = currentSize; self.validatedInitial = currentSize > 0; self.lastUpdateTime = Date()

        var req = baseRequest
        if currentSize > 0 { req.setValue("bytes=\(currentSize)-", forHTTPHeaderField: "Range") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25; cfg.timeoutIntervalForResource = 3600; cfg.waitsForConnectivity = false
        let urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = urlSession

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.lock.lock(); self.continuation = cont; self.lock.unlock()
                urlSession.dataTask(with: req).resume()
            }
        } onCancel: { urlSession.invalidateAndCancel() }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.allow); return }
        if AvengerMediaValidator.isDisallowedContentType(http.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType) {
            lock.lock(); customError = AvengerDownloadError.invalidMediaResponse("Server sent HTML instead of video."); lock.unlock()
            completionHandler(.cancel); return
        }
        if http.statusCode == 416 {
            lock.lock(); let ok = existingOffset > 0; lock.unlock()
            if ok { completionHandler(.cancel); finish(error: nil); return }
        }
        guard (200...299).contains(http.statusCode) else {
            lock.lock(); customError = AvengerDownloadError.httpStatus(http.statusCode); lock.unlock()
            completionHandler(.cancel); return
        }
        lock.lock(); defer { lock.unlock() }
        guard let fileURL = partialFileURL else { completionHandler(.cancel); return }
        do {
            if http.statusCode == 206 && existingOffset > 0 {
                if let r = http.value(forHTTPHeaderField: "Content-Range"), let t = r.split(separator: "/").last, let parsed = Int64(t) { totalExpected = parsed }
                else if http.expectedContentLength > 0 { totalExpected = existingOffset + http.expectedContentLength }
                if !FileManager.default.fileExists(atPath: fileURL.path) { FileManager.default.createFile(atPath: fileURL.path, contents: nil) }
                let fh = try FileHandle(forWritingTo: fileURL); try fh.seekToEnd(); fileHandle = fh
            } else {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
                fileHandle = try FileHandle(forWritingTo: fileURL)
                existingOffset = 0; writtenBytes = 0; lastReportedBytes = 0; validatedInitial = false
                totalExpected = max(0, http.expectedContentLength)
            }
            completionHandler(.allow)
        } catch { completionHandler(.cancel) }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if !validatedInitial {
            validatedInitial = true
            if AvengerMediaValidator.inspect(data: data) == .invalidHTML {
                customError = AvengerDownloadError.invalidMediaResponse("Server blocked download with HTML page.")
                lock.unlock(); dataTask.cancel(); return
            }
        }
        do { try fileHandle?.write(contentsOf: data) } catch {
            lock.unlock(); dataTask.cancel(); finish(error: error); return
        }
        writtenBytes += Int64(data.count)
        let now = Date(), dt = now.timeIntervalSince(lastUpdateTime)
        var emit = false, speed = 0.0
        if dt >= 0.25 {
            speed = Double(max(0, writtenBytes - lastReportedBytes)) / dt
            lastUpdateTime = now; lastReportedBytes = writtenBytes; emit = true
        }
        let cur = writtenBytes, exp = totalExpected, cb = onProgress
        lock.unlock()
        if emit { cb?(cur, exp, speed) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let custom = customError; lock.unlock()
        finish(error: custom ?? error)
    }

    private func finish(error: Error?) {
        lock.lock()
        if didFinish { lock.unlock(); return }
        didFinish = true; try? fileHandle?.close(); fileHandle = nil
        let cont = continuation; continuation = nil; let s = session; session = nil
        lock.unlock()
        s?.finishTasksAndInvalidate()
        if let e = error { cont?.resume(throwing: e) } else { cont?.resume(returning: ()) }
    }
}

private final class AvengerTurboChunkDownloader: NSObject, URLSessionDownloadDelegate {
    private let lock = NSLock()
    private var bytesByTask: [Int: Int64] = [:], completed: [Int: URL] = [:], order: [Int: Int] = [:]
    private var totalExpected: Int64 = 0, remaining = 0, finished = false, lastUpdate = Date(), lastBytes: Int64 = 0
    private var onProgress: ((Int64, Int64, Double) -> Void)?, cont: CheckedContinuation<[URL], Error>?, session: URLSession?, tempDir: URL?

    func downloadChunks(requests: [URLRequest], totalSize: Int64, tempDir: URL, onProgress: @escaping (Int64, Int64, Double) -> Void) async throws -> [URL] {
        self.totalExpected = totalSize; self.remaining = requests.count; self.onProgress = onProgress; self.tempDir = tempDir
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = max(6, requests.count); cfg.timeoutIntervalForRequest = 20; cfg.timeoutIntervalForResource = 3600
        let urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = urlSession
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                self.lock.lock(); self.cont = c; self.lock.unlock()
                for (i, r) in requests.enumerated() {
                    let t = urlSession.downloadTask(with: r)
                    self.lock.lock(); self.order[t.taskIdentifier] = i; self.bytesByTask[t.taskIdentifier] = 0; self.lock.unlock()
                    t.resume()
                }
            }
        } onCancel: { urlSession.invalidateAndCancel() }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bw: Int64, totalBytesWritten tbw: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        bytesByTask[downloadTask.taskIdentifier] = tbw
        let sum = bytesByTask.values.reduce(0, +), now = Date(), dt = now.timeIntervalSince(lastUpdate)
        var emit = false, speed = 0.0
        if dt >= 0.25 { speed = Double(max(0, sum - lastBytes)) / dt; lastUpdate = now; lastBytes = sum; emit = true }
        let exp = totalExpected, cb = onProgress
        lock.unlock()
        if emit { cb?(sum, exp, speed) }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        if let http = downloadTask.response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) { fail(AvengerDownloadError.httpStatus(http.statusCode)); return }
            if AvengerMediaValidator.isDisallowedContentType(http.value(forHTTPHeaderField: "Content-Type")) {
                fail(AvengerDownloadError.invalidMediaResponse("Server sent HTML chunk.")); return
            }
        }
        lock.lock(); let idx = order[downloadTask.taskIdentifier] ?? 0; let dir = tempDir ?? FileManager.default.temporaryDirectory; lock.unlock()
        let dst = dir.appendingPathComponent("chunk_\(idx)_\(UUID().uuidString).tmp")
        do { try? FileManager.default.removeItem(at: dst); try FileManager.default.moveItem(at: loc, to: dst) } catch { fail(error); return }
        lock.lock()
        completed[idx] = dst; remaining -= 1
        let done = (remaining == 0 && !finished)
        let urls = done ? completed.keys.sorted().compactMap { completed[$0] } : []
        let c = done ? cont : nil
        if done { finished = true; cont = nil }
        lock.unlock()
        if done { s.finishTasksAndInvalidate(); c?.resume(returning: urls) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { if let e = error { fail(e) } }

    private func fail(_ e: Error) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true; let c = cont; cont = nil; let s = session; session = nil
        lock.unlock()
        s?.invalidateAndCancel(); c?.resume(throwing: e)
    }
}

// MARK: - Download Manager

final class AvengerDownloadManager: ObservableObject {
    @Published var items: [AvengerDownloadTaskItem] = [] { didSet { saveItems() } }
    @Published var promptSaveItem: AvengerDownloadTaskItem?
    @Published var isNetworkOnline = true
    @Published var turboModeEnabled = false

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private let storageKey = "avenger_downloads_v2"
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "avenger.download.netmonitor")
    private var primaryUserAgent = AvengerDesktopSpoof.desktopPCUserAgent

    var downloadsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("AvengerDownloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }

    var partialsDirectory: URL {
        let dir = downloadsDirectory.appendingPathComponent("Partials", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }

    var activeCount: Int { items.filter { [.downloading, .merging, .waitingForNetwork].contains($0.status) }.count }

    init() {
        loadItems()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            DispatchQueue.main.async {
                guard let self = self else { return }
                let wasOff = !self.isNetworkOnline
                self.isNetworkOnline = online
                if online && (wasOff || self.items.contains(where: { $0.status == .waitingForNetwork })) {
                    self.items.filter { $0.status == .waitingForNetwork }.forEach { self.resumeDownload($0.id) }
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }
    deinit { pathMonitor.cancel() }

    func fileURL(for item: AvengerDownloadTaskItem) -> URL { downloadsDirectory.appendingPathComponent(item.localFileName) }
    private func partialFileURL(for id: UUID) -> URL { partialsDirectory.appendingPathComponent("\(id.uuidString).part") }
    private func hlsCacheDirectory(for id: UUID) -> URL {
        let d = partialsDirectory.appendingPathComponent("HLS_\(id.uuidString)", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }

    func resolveOptions(from detected: [AvengerDetectedVideo], webView: WKWebView) async -> [AvengerDetectedVideo] {
        var resolved: [AvengerDetectedVideo] = [], seen = Set<String>()
        let ua = await MainActor.run { webView.customUserAgent ?? AvengerDesktopSpoof.desktopPCUserAgent }
        self.primaryUserAgent = ua
        for item in detected {
            if item.format == "HLS", let u = URL(string: item.url) {
                let variants = await parseHLSVariants(masterURL: u, baseTitle: item.title, referer: item.referer, ua: ua, duration: item.durationSeconds, isLikelyAd: item.isLikelyAd)
                if !variants.isEmpty {
                    for v in variants where seen.insert(v.url).inserted { resolved.append(v) }
                    continue
                }
            }
            if seen.insert(item.url).inserted { resolved.append(item) }
        }
        return resolved.sorted { a, b in
            if a.isLikelyAd != b.isLikelyAd { return !a.isLikelyAd }
            if a.sortScore != b.sortScore { return a.sortScore > b.sortScore }
            return a.durationSeconds > b.durationSeconds
        }
    }

    private func parseHLSVariants(masterURL: URL, baseTitle: String, referer: String, ua: String, duration: Double, isLikelyAd: Bool) async -> [AvengerDetectedVideo] {
        guard let (data, _) = try? await fetchWithBypassProfiles(url: masterURL, referer: referer, primaryUA: ua),
              let text = String(data: data, encoding: .utf8), text.contains("#EXT-X-STREAM-INF") else { return [] }
        var out: [AvengerDetectedVideo] = [], pending: String?
        for line in text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if line.hasPrefix("#EXT-X-STREAM-INF:") { pending = line }
            else if let info = pending, !line.isEmpty, !line.hasPrefix("#"), let u = URL(string: line, relativeTo: masterURL)?.absoluteURL {
                let (lbl, score) = extractHLSQuality(from: info)
                out.append(.init(title: baseTitle, url: u.absoluteString, qualityLabel: lbl, format: "HLS", referer: referer, sortScore: score, estimatedBytes: nil, durationSeconds: duration, isLikelyAd: isLikelyAd))
                pending = nil
            }
        }
        return out
    }

    private func extractHLSQuality(from info: String) -> (String, Int) {
        if let r = info.range(of: "RESOLUTION=") {
            let tok = info[r.upperBound...].split(separator: ",").first.map(String.init) ?? ""
            let dims = tok.lowercased().split(separator: "x")
            if dims.count == 2, let h = Int(dims[1]) {
                let tag = h >= 2160 ? "2160p 4K" : h >= 1440 ? "1440p QHD" : h >= 1080 ? "1080p Full HD" : h >= 720 ? "720p HD" : h >= 480 ? "480p SD" : "\(h)p"
                return (tag, h)
            }
        }
        if let r = info.range(of: "BANDWIDTH="), let bw = Int(info[r.upperBound...].split(separator: ",").first.map(String.init) ?? "") {
            return ("\(bw / 1000) kbps", bw / 10000)
        }
        return ("HLS Stream", 500)
    }

    func startDownload(option: AvengerDetectedVideo, webView: WKWebView) {
        primaryUserAgent = webView.customUserAgent ?? AvengerDesktopSpoof.desktopPCUserAgent
        let ext = option.format == "WEBM" ? "webm" : "mp4"
        let fileName = "\(sanitizeFileName(option.title))_\(Int(Date().timeIntervalSince1970)).\(ext)"
        let item = AvengerDownloadTaskItem(
            title: option.title.isEmpty ? "Video" : option.title, qualityLabel: option.qualityLabel,
            sourceURL: option.url, refererURL: option.referer, format: option.format, localFileName: fileName,
            status: .downloading, progress: 0, downloadedBytes: 0, totalBytes: option.estimatedBytes ?? 0,
            speedBytesPerSec: 0, statusNote: "Connecting...", errorMessage: nil, useTurboMode: turboModeEnabled
        )
        items.insert(item, at: 0)
        launchDownloadJob(for: item.id)
    }

    func pauseDownload(_ id: UUID) {
        activeTasks[id]?.cancel(); activeTasks.removeValue(forKey: id)
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].status = .paused; items[i].speedBytesPerSec = 0; items[i].statusNote = "Paused — tap Resume"
        }
    }

    func resumeDownload(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), activeTasks[id] == nil else { return }
        items[i].status = .downloading; items[i].errorMessage = nil; items[i].statusNote = "Resuming..."
        launchDownloadJob(for: id)
    }

    func cancelDownload(_ id: UUID) {
        activeTasks[id]?.cancel(); activeTasks.removeValue(forKey: id); cleanupPartials(for: id)
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].status = .cancelled; items[i].speedBytesPerSec = 0; items[i].statusNote = nil }
    }

    func deleteDownload(_ item: AvengerDownloadTaskItem) {
        activeTasks[item.id]?.cancel(); activeTasks.removeValue(forKey: item.id); cleanupPartials(for: item.id)
        try? FileManager.default.removeItem(at: fileURL(for: item))
        items.removeAll { $0.id == item.id }
    }

    private func cleanupPartials(for id: UUID) {
        try? FileManager.default.removeItem(at: partialFileURL(for: id))
        try? FileManager.default.removeItem(at: partialsDirectory.appendingPathComponent("HLS_\(id.uuidString)", isDirectory: true))
    }

    private func launchDownloadJob(for itemID: UUID) {
        guard let snap = items.first(where: { $0.id == itemID }), let url = URL(string: snap.sourceURL) else { return }
        activeTasks[itemID] = Task { [weak self] in
            guard let self = self else { return }
            let dest = self.downloadsDirectory.appendingPathComponent(snap.localFileName)
            do {
                if snap.format == "HLS" || snap.sourceURL.lowercased().contains(".m3u8") {
                    try await self.downloadResumableHLS(playlistURL: url, referer: snap.refererURL, destinationURL: dest, itemID: itemID)
                } else {
                    try await self.downloadResumableDirect(sourceURL: url, referer: snap.refererURL, useTurbo: snap.useTurboMode, destinationURL: dest, itemID: itemID)
                }
                let finalURL = try self.validateAndFinalizeFile(at: dest)
                let finalSize = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? Int64) ?? 0
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == itemID }) {
                        self.items[i].localFileName = finalURL.lastPathComponent
                        self.items[i].status = .completed; self.items[i].progress = 1.0
                        self.items[i].statusNote = nil; self.items[i].errorMessage = nil; self.items[i].speedBytesPerSec = 0
                        if finalSize > 0 { self.items[i].downloadedBytes = finalSize; self.items[i].totalBytes = finalSize }
                        self.promptSaveItem = self.items[i]
                    }
                    self.activeTasks.removeValue(forKey: itemID)
                }
            } catch is CancellationError {
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == itemID }), self.items[i].status == .downloading {
                        self.items[i].status = .paused; self.items[i].speedBytesPerSec = 0
                    }
                    self.activeTasks.removeValue(forKey: itemID)
                }
            } catch {
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == itemID }) {
                        self.items[i].speedBytesPerSec = 0
                        if avengerIsRecoverableNetworkError(error) {
                            self.items[i].status = .waitingForNetwork
                            self.items[i].statusNote = "Connection lost — auto-resumes when online"
                            self.items[i].errorMessage = error.localizedDescription
                        } else if let e = error as? AvengerDownloadError, e.isServerBlockOrExpired {
                            self.items[i].status = .paused
                            self.items[i].statusNote = "Server blocked or link expired"
                            self.items[i].errorMessage = e.localizedDescription
                        } else {
                            self.items[i].status = .failed; self.items[i].statusNote = nil
                            self.items[i].errorMessage = error.localizedDescription
                        }
                    }
                    self.activeTasks.removeValue(forKey: itemID)
                }
            }
        }
    }

    private func validateAndFinalizeFile(at url: URL) throws -> URL {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if size < 4096 {
            try? FileManager.default.removeItem(at: url)
            throw AvengerDownloadError.invalidMediaResponse("Downloaded file was empty or blocked. Tap Refresh Link.")
        }
        switch AvengerMediaValidator.inspectFile(at: url) {
        case .invalidHTML:
            try? FileManager.default.removeItem(at: url)
            throw AvengerDownloadError.invalidMediaResponse("Server sent HTML instead of video. Tap Refresh Link.")
        case .mpegTS:
            if url.pathExtension.lowercased() != "ts" {
                let ts = url.deletingPathExtension().appendingPathExtension("ts")
                try? FileManager.default.removeItem(at: ts); try FileManager.default.moveItem(at: url, to: ts)
                return ts
            }
            return url
        case .webm:
            if url.pathExtension.lowercased() != "webm" {
                let w = url.deletingPathExtension().appendingPathExtension("webm")
                try? FileManager.default.removeItem(at: w); try FileManager.default.moveItem(at: url, to: w)
                return w
            }
            return url
        case .mp4, .unknown:
            return url
        }
    }

    private func downloadResumableDirect(sourceURL: URL, referer: String, useTurbo: Bool, destinationURL: URL, itemID: UUID) async throws {
        let partialURL = partialFileURL(for: itemID)
        let profiles = AvengerBypassProfile.profiles(primaryUA: primaryUserAgent)
        let hasPartial = ((try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? Int64) ?? 0) > 0
        if useTurbo && !hasPartial, (try? await attemptTurbo4x(sourceURL: sourceURL, referer: referer, profile: profiles[0], destinationURL: destinationURL, itemID: itemID)) == true {
            return
        }
        try Task.checkCancellation()
        var lastError: Error = AvengerDownloadError.httpStatus(410)
        for (idx, profile) in profiles.enumerated() {
            try Task.checkCancellation()
            if idx > 0 { await updateNote(itemID, "Bypassing block: \(profile.name)...") }
            var retry = 0
            while retry < 3 {
                try Task.checkCancellation()
                let req = await buildRequest(for: sourceURL, referer: referer, profile: profile)
                do {
                    try await AvengerStreamingDownloader().stream(request: req, to: partialURL) { [weak self] w, exp, spd in
                        DispatchQueue.main.async {
                            guard let self = self, let i = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                            self.items[i].downloadedBytes = w; self.items[i].speedBytesPerSec = spd
                            if exp > 0 { self.items[i].totalBytes = exp; self.items[i].progress = min(0.98, Double(w) / Double(exp)) }
                            self.items[i].statusNote = idx == 0 ? nil : "Bypass: \(profile.name)"
                        }
                    }
                    try? FileManager.default.removeItem(at: destinationURL)
                    try FileManager.default.moveItem(at: partialURL, to: destinationURL)
                    return
                } catch is CancellationError { throw CancellationError() }
                catch {
                    lastError = error
                    if avengerIsRecoverableNetworkError(error) {
                        retry += 1
                        if retry < 3 {
                            await updateNote(itemID, "Network lost — retrying (\(retry)/3)...")
                            try await Task.sleep(nanoseconds: UInt64(retry * 2) * 1_000_000_000)
                            continue
                        }
                        throw error
                    }
                    if case AvengerDownloadError.invalidMediaResponse(_) = error { try? FileManager.default.removeItem(at: partialURL) }
                    break
                }
            }
        }
        throw lastError
    }

    private func attemptTurbo4x(sourceURL: URL, referer: String, profile: AvengerBypassProfile, destinationURL: URL, itemID: UUID) async throws -> Bool {
        var probe = await buildRequest(for: sourceURL, referer: referer, profile: profile)
        probe.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let (_, resp) = try await URLSession.shared.data(for: probe)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 206,
              !AvengerMediaValidator.isDisallowedContentType(http.value(forHTTPHeaderField: "Content-Type")),
              let total = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) }),
              total >= 5_000_000 else { return false }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("turbo_\(itemID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let base = await buildRequest(for: sourceURL, referer: referer, profile: profile)
        let chunk = total / 4
        let reqs: [URLRequest] = (0..<4).map { i in
            var r = base; let s = Int64(i) * chunk; let e = i == 3 ? total - 1 : s + chunk - 1
            r.setValue("bytes=\(s)-\(e)", forHTTPHeaderField: "Range"); return r
        }
        await updateNote(itemID, "Turbo 4x Speed...")
        let parts = try await AvengerTurboChunkDownloader().downloadChunks(requests: reqs, totalSize: total, tempDir: tempDir) { [weak self] w, exp, spd in
            DispatchQueue.main.async {
                guard let self = self, let i = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                self.items[i].downloadedBytes = w; self.items[i].totalBytes = exp; self.items[i].speedBytesPerSec = spd
                if exp > 0 { self.items[i].progress = min(0.98, Double(w) / Double(exp)) }
            }
        }
        await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == itemID }) { self.items[i].status = .merging; self.items[i].progress = 0.99 } }
        try mergeFiles(parts, into: destinationURL)
        return true
    }

    private func downloadResumableHLS(playlistURL: URL, referer: String, destinationURL: URL, itemID: UUID) async throws {
        let (data, prof) = try await fetchWithBypassProfiles(url: playlistURL, referer: referer, primaryUA: primaryUserAgent)
        guard var text = String(data: data, encoding: .utf8), text.contains("#EXTM3U") else {
            throw AvengerDownloadError.invalidPlaylist("Invalid HLS playlist. Tap Refresh Link.")
        }
        var baseURL = playlistURL
        if text.contains("#EXT-X-STREAM-INF") {
            let variants = await parseHLSVariants(masterURL: playlistURL, baseTitle: "Video", referer: referer, ua: prof.userAgent, duration: 0, isLikelyAd: false)
            if let best = variants.sorted(by: { $0.sortScore > $1.sortScore }).first, let bu = URL(string: best.url) {
                baseURL = bu
                let (vd, _) = try await fetchWithBypassProfiles(url: bu, referer: referer, primaryUA: prof.userAgent)
                if let vt = String(data: vd, encoding: .utf8) { text = vt }
            }
        }
        if text.contains("#EXT-X-KEY") && !text.contains("METHOD=NONE") { throw AvengerDownloadError.encryptedStream }

        var segURLs: [URL] = []
        for line in text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if line.hasPrefix("#EXT-X-MAP:"), let r = line.range(of: "URI=\"") {
                let tail = line[r.upperBound...]
                if let end = tail.firstIndex(of: "\""), let u = URL(string: String(tail[..<end]), relativeTo: baseURL)?.absoluteURL { segURLs.append(u) }
            } else if !line.isEmpty && !line.hasPrefix("#"), let u = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                segURLs.append(u)
            }
        }
        guard !segURLs.isEmpty else { throw AvengerDownloadError.noSegments }

        let cacheDir = hlsCacheDirectory(for: itemID), total = segURLs.count
        var doneCount = 0, existingBytes: Int64 = 0, pending: [Int] = []
        for i in 0..<total {
            let f = cacheDir.appendingPathComponent("seg_\(i).ts")
            if let sz = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int64), sz > 0 { doneCount += 1; existingBytes += sz }
            else { pending.append(i) }
        }

        let start = Date(); var sessBytes: Int64 = 0
        let cfg = URLSessionConfiguration.ephemeral; cfg.httpMaximumConnectionsPerHost = 6; cfg.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: cfg); defer { session.finishTasksAndInvalidate() }
        let profiles = AvengerBypassProfile.profiles(primaryUA: primaryUserAgent)
        var nextPos = 0

        try await withThrowingTaskGroup(of: Int64.self) { group in
            func enqueue(_ idx: Int) {
                let u = segURLs[idx], dst = cacheDir.appendingPathComponent("seg_\(idx).ts")
                group.addTask {
                    try Task.checkCancellation()
                    let raw = try await self.downloadSegment(url: u, referer: referer, profiles: profiles, session: session)
                    let clean = AvengerMediaValidator.cleanSegmentData(raw)
                    try clean.write(to: dst)
                    return Int64(clean.count)
                }
            }
            while nextPos < min(3, pending.count) { enqueue(pending[nextPos]); nextPos += 1 }
            for try await b in group {
                doneCount += 1; sessBytes += b
                let totalNow = existingBytes + sessBytes
                let spd = Double(sessBytes) / max(0.25, Date().timeIntervalSince(start))
                let prog = min(0.98, Double(doneCount) / Double(total))
                await MainActor.run {
                    if let r = self.items.firstIndex(where: { $0.id == itemID }) {
                        self.items[r].progress = prog; self.items[r].downloadedBytes = totalNow
                        self.items[r].totalBytes = Int64(Double(totalNow) / max(0.01, prog))
                        self.items[r].speedBytesPerSec = spd; self.items[r].statusNote = "Segment \(doneCount)/\(total)"
                    }
                }
                if nextPos < pending.count { enqueue(pending[nextPos]); nextPos += 1 }
            }
        }

        await MainActor.run { if let r = self.items.firstIndex(where: { $0.id == itemID }) { self.items[r].status = .merging; self.items[r].progress = 0.99; self.items[r].statusNote = "Combining segments..." } }
        try mergeFiles((0..<total).map { cacheDir.appendingPathComponent("seg_\($0).ts") }, into: destinationURL)
        try? FileManager.default.removeItem(at: cacheDir)
    }

    private func downloadSegment(url: URL, referer: String, profiles: [AvengerBypassProfile], session: URLSession) async throws -> Data {
        var lastErr: Error = AvengerDownloadError.httpStatus(410)
        for p in profiles {
            for attempt in 0..<2 {
                try Task.checkCancellation()
                let req = await buildRequest(for: url, referer: referer, profile: p)
                do {
                    let (d, r) = try await session.data(for: req)
                    if let h = r as? HTTPURLResponse {
                        if (200...299).contains(h.statusCode) {
                            if AvengerMediaValidator.isDisallowedContentType(h.value(forHTTPHeaderField: "Content-Type")) || AvengerMediaValidator.inspect(data: d) == .invalidHTML {
                                lastErr = AvengerDownloadError.invalidMediaResponse("HTML segment"); break
                            }
                            return d
                        }
                        lastErr = AvengerDownloadError.httpStatus(h.statusCode)
                        if [403, 410, 429, 503].contains(h.statusCode) { break }
                    } else { return d }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    lastErr = error
                    if avengerIsRecoverableNetworkError(error) && attempt == 0 { try await Task.sleep(nanoseconds: 1_500_000_000); continue }
                    throw error
                }
            }
        }
        throw lastErr
    }

    private func fetchWithBypassProfiles(url: URL, referer: String, primaryUA: String) async throws -> (Data, AvengerBypassProfile) {
        var lastErr: Error = AvengerDownloadError.httpStatus(410)
        for p in AvengerBypassProfile.profiles(primaryUA: primaryUA) {
            try Task.checkCancellation()
            let req = await buildRequest(for: url, referer: referer, profile: p)
            do {
                let (d, r) = try await URLSession.shared.data(for: req)
                if let h = r as? HTTPURLResponse {
                    if (200...299).contains(h.statusCode) {
                        if AvengerMediaValidator.inspect(data: d) == .invalidHTML { lastErr = AvengerDownloadError.invalidMediaResponse("HTML response"); continue }
                        return (d, p)
                    }
                    lastErr = AvengerDownloadError.httpStatus(h.statusCode)
                } else { return (d, p) }
            } catch {
                lastErr = error
                if avengerIsRecoverableNetworkError(error) { throw error }
            }
        }
        throw lastErr
    }

    private func buildRequest(for url: URL, referer: String, profile: AvengerBypassProfile) async -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        switch profile.refererMode {
        case .fullPage: if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
        case .rootDomain: if let u = URL(string: referer), let sc = u.scheme, let h = u.host { req.setValue("\(sc)://\(h)/", forHTTPHeaderField: "Referer") }
        case .none: break
        }
        if profile.includeOrigin, let u = URL(string: referer), let sc = u.scheme, let h = u.host { req.setValue("\(sc)://\(h)", forHTTPHeaderField: "Origin") }
        if profile.includeSecFetch {
            req.setValue("video", forHTTPHeaderField: "Sec-Fetch-Dest")
            req.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode")
            req.setValue(URL(string: referer)?.host == url.host ? "same-origin" : "cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
        }
        if profile.includeCookies, let c = await cookieHeader(for: url) { req.setValue(c, forHTTPHeaderField: "Cookie") }
        return req
    }

    private func cookieHeader(for url: URL) async -> String? {
        let all: [HTTPCookie] = await withCheckedContinuation { cont in
            DispatchQueue.main.async { WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) } }
        }
        let host = (url.host ?? "").lowercased()
        let match = all.filter { let d = $0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")); return host == d || host.hasSuffix("." + d) }
        return match.isEmpty ? nil : match.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private func mergeFiles(_ parts: [URL], into dest: URL) throws {
        try? FileManager.default.removeItem(at: dest)
        if parts.count == 1 { try FileManager.default.moveItem(at: parts[0], to: dest); return }
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let w = try FileHandle(forWritingTo: dest); defer { try? w.close() }
        for p in parts {
            let r = try FileHandle(forReadingFrom: p); defer { try? r.close() }
            while let chunk = try r.read(upToCount: 1_048_576), !chunk.isEmpty { try w.write(contentsOf: chunk) }
        }
    }

    private func updateNote(_ id: UUID, _ note: String) async {
        await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i].statusNote = note } }
    }

    private func sanitizeFileName(_ s: String) -> String {
        let clean = s.components(separatedBy: CharacterSet(charactersIn: "/\\?%*|\"<>:")).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Video" : String(clean.prefix(45))
    }

    private func loadItems() {
        guard let d = UserDefaults.standard.data(forKey: storageKey), let decoded = try? JSONDecoder().decode([AvengerDownloadTaskItem].self, from: d) else { return }
        items = decoded.map { var c = $0; if c.status == .downloading || c.status == .merging { c.status = .paused; c.speedBytesPerSec = 0; c.statusNote = "Paused — tap Resume" }; return c }
    }

    private func saveItems() { if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: storageKey) } }
}

// MARK: - Tab Model (Ad Blocker, 100% Pop-Up Blocker, Desktop Spoof & Full-Screen Support)

private final class AvengerWeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: AvengerTab?
    init(target: AvengerTab) { self.target = target }
    func userContentController(_ ucc: WKUserContentController, didReceive msg: WKScriptMessage) { target?.handleScriptMessage(msg) }
}

final class AvengerTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate {
    let id = UUID()
    let isPrivate: Bool

    @Published var isStartPage = true
    @Published var title = "Start Page"
    @Published var urlString = ""
    @Published var displayHost = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var estimatedProgress = 0.0
    @Published var snapshot: UIImage?
    @Published var isScrolledCompact = false
    @Published var detectedVideos: [AvengerDetectedVideo] = []
    @Published var isInWebFullscreen = false

    let webView: WKWebView
    var onRecordHistory: ((String, String) -> Void)?
    var onOpenVideoPicker: (() -> Void)?
    var onBlockedAd: (() -> Void)?
    var onBlockedPopup: ((String) -> Void)?

    var isAdaptiveDarkEnabled: Bool
    var isMobileMode: Bool
    var isAdBlockerEnabled: Bool
    var isPopUpBlockerEnabled: Bool

    private var observations: [NSKeyValueObservation] = []
    private var lastScrollY: CGFloat = 0
    private var lastUserEnteredHost: String?

    init(isPrivate: Bool, adaptiveDark: Bool, isMobileMode: Bool, adBlocker: Bool, popUpBlocker: Bool) {
        self.isPrivate = isPrivate; self.isAdaptiveDarkEnabled = adaptiveDark; self.isMobileMode = isMobileMode
        self.isAdBlockerEnabled = adBlocker; self.isPopUpBlockerEnabled = popUpBlocker

        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = !popUpBlocker
        cfg.defaultWebpagePreferences.preferredContentMode = isMobileMode ? .mobile : .desktop
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        if isPrivate { cfg.websiteDataStore = .nonPersistent() }

        self.webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()

        webView.configuration.userContentController.add(AvengerWeakScriptHandler(target: self), name: "avengerVideo")
        configureUserScriptsAndRules()
        webView.navigationDelegate = self; webView.uiDelegate = self; webView.scrollView.delegate = self
        webView.allowsBackForwardNavigationGestures = true; webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.customUserAgent = isMobileMode ? nil : AvengerDesktopSpoof.desktopPCUserAgent
        setupObservers()
    }

    deinit { webView.configuration.userContentController.removeScriptMessageHandler(forName: "avengerVideo") }

    func configureUserScriptsAndRules() {
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.removeAllContentRuleLists()
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = !isPopUpBlockerEnabled
        webView.configuration.preferences.isElementFullscreenEnabled = true

        if !isMobileMode {
            ucc.addUserScript(WKUserScript(source: AvengerDesktopSpoof.spoofJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        ucc.addUserScript(WKUserScript(source: AvengerProtectionScripts.fullscreenBridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if isPopUpBlockerEnabled {
            ucc.addUserScript(WKUserScript(source: AvengerProtectionScripts.popUpBlockerJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        if isAdBlockerEnabled {
            ucc.addUserScript(WKUserScript(source: AvengerProtectionScripts.adBlockerJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            AvengerAdBlockerEngine.shared.prepareRuleList { [weak self] list in
                guard let self = self, self.isAdBlockerEnabled, let list = list else { return }
                self.webView.configuration.userContentController.add(list)
            }
        }
        ucc.addUserScript(WKUserScript(source: AvengerVideoSniffer.networkHookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: AvengerVideoSniffer.videoOverlayJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    }

    func updateProtectionSettings(adBlocker: Bool, popUpBlocker: Bool, reload: Bool = true) {
        isAdBlockerEnabled = adBlocker; isPopUpBlockerEnabled = popUpBlocker
        configureUserScriptsAndRules()
        if reload && !isStartPage { webView.reload() }
    }

    func enterActiveVideoFullscreen() {
        webView.evaluateJavaScript("if (window.__avengerEnterVideoFullscreen) window.__avengerEnterVideoFullscreen();", completionHandler: nil)
    }

    func refreshDetectedVideos() {
        detectedVideos.removeAll()
        webView.evaluateJavaScript("if (window.__avengerResetAndRescan) window.__avengerResetAndRescan();", completionHandler: nil)
    }

    func handleScriptMessage(_ msg: WKScriptMessage) {
        guard let body = msg.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "stream":
            guard let url = body["url"] as? String, !url.isEmpty else { return }
            let quality = (body["quality"] as? String) ?? "Direct Video"
            let format = (body["format"] as? String) ?? "MP4"
            let title = (body["title"] as? String) ?? self.title
            let referer = (body["referer"] as? String) ?? self.urlString
            let size = (body["size"] as? NSNumber)?.int64Value ?? 0
            let dur = (body["duration"] as? NSNumber)?.doubleValue ?? 0
            let isAd = (body["isAd"] as? Bool) ?? false
            let det = AvengerDetectedVideo(title: title, url: url, qualityLabel: quality, format: format, referer: referer,
                                           sortScore: Self.qualityScore(quality, format), estimatedBytes: size > 0 ? size : nil,
                                           durationSeconds: dur, isLikelyAd: isAd)
            DispatchQueue.main.async {
                if let i = self.detectedVideos.firstIndex(where: { $0.url == det.url }) {
                    if dur > 0 { self.detectedVideos[i].durationSeconds = dur; self.detectedVideos[i].isLikelyAd = isAd }
                } else { self.detectedVideos.append(det) }
            }
        case "openPicker": DispatchQueue.main.async { self.onOpenVideoPicker?() }
        case "clearStreams": DispatchQueue.main.async { self.detectedVideos.removeAll() }
        case "blockedAd": DispatchQueue.main.async { self.onBlockedAd?() }
        case "blockedPopup":
            let detail = (body["detail"] as? String) ?? "Pop-up"
            DispatchQueue.main.async { self.onBlockedPopup?(detail) }
        default: break
        }
    }

    private static func qualityScore(_ label: String, _ format: String) -> Int {
        let l = label.lowercased()
        if l.contains("2160") || l.contains("4k") { return 2160 }
        if l.contains("1440") { return 1440 }
        if l.contains("1080") { return 1080 }
        if l.contains("720") { return 720 }
        if l.contains("480") { return 480 }
        if l.contains("360") { return 360 }
        if l.contains("240") { return 240 }
        return format == "MP4" ? 800 : 750
    }

    private func setupObservers() {
        observations = [
            webView.observe(\.canGoBack, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.isLoading = w.isLoading } },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.estimatedProgress = w.estimatedProgress } },
            webView.observe(\.fullscreenState, options: [.new]) { [weak self] w, _ in
                DispatchQueue.main.async {
                    let active = (w.fullscreenState == .enteringFullscreen || w.fullscreenState == .inFullscreen)
                    withAnimation(.easeInOut(duration: 0.2)) { self?.isInWebFullscreen = active }
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] w, _ in
                DispatchQueue.main.async {
                    guard let self = self, !self.isStartPage else { return }
                    let t = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    self.title = t.isEmpty ? self.displayHost : t
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] w, _ in
                DispatchQueue.main.async {
                    guard let self = self, let u = w.url, !self.isStartPage else { return }
                    if self.urlString != u.absoluteString { self.detectedVideos.removeAll() }
                    self.urlString = u.absoluteString
                    self.displayHost = Self.cleanHost(from: u)
                }
            }
        ]
    }

    static func cleanHost(from url: URL) -> String {
        guard let h = url.host else { return url.absoluteString }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private func buildRequest(for url: URL) -> URLRequest {
        var finalURL = url
        if !isMobileMode, var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let h = c.host, h.lowercased().hasPrefix("m.") {
            c.host = "www." + String(h.dropFirst(2))
            if let u = c.url { finalURL = u }
        }
        var req = URLRequest(url: finalURL)
        if !isMobileMode {
            req.setValue(AvengerDesktopSpoof.desktopPCUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("?0", forHTTPHeaderField: "Sec-CH-UA-Mobile")
            req.setValue("\"Windows\"", forHTTPHeaderField: "Sec-CH-UA-Platform")
            req.setValue("\"Google Chrome\";v=\"131\", \"Chromium\";v=\"131\", \"Not_A Brand\";v=\"24\"", forHTTPHeaderField: "Sec-CH-UA")
        }
        return req
    }

    func loadInput(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let url: URL?
        if t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://") { url = URL(string: t) }
        else if !t.contains(" ") && (t.contains(".") || t.lowercased().hasPrefix("localhost")) { url = URL(string: "https://\(t)") }
        else { url = URL(string: "https://www.google.com/search?q=\(t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t)") }
        guard let target = url else { return }
        lastUserEnteredHost = target.host?.lowercased()
        isStartPage = false; isScrolledCompact = false; detectedVideos.removeAll()
        urlString = target.absoluteString; displayHost = Self.cleanHost(from: target); title = displayHost
        webView.load(buildRequest(for: target))
    }

    func goHome() {
        webView.stopLoading(); isStartPage = true; isScrolledCompact = false; isInWebFullscreen = false
        detectedVideos.removeAll(); title = "Start Page"; urlString = ""; displayHost = ""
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
        webView.evaluateJavaScript(enabled ? AvengerDarkModeScript.enableJS : AvengerDarkModeScript.disableJS, completionHandler: nil)
    }

    func applyMobileMode(_ mobileEnabled: Bool, reload: Bool = true) {
        isMobileMode = mobileEnabled
        webView.configuration.defaultWebpagePreferences.preferredContentMode = mobileEnabled ? .mobile : .desktop
        webView.customUserAgent = mobileEnabled ? nil : AvengerDesktopSpoof.desktopPCUserAgent
        configureUserScriptsAndRules()
        if reload && !isStartPage {
            detectedVideos.removeAll()
            if let u = webView.url { webView.load(buildRequest(for: u)) } else { webView.reload() }
        }
    }

    func captureSnapshot() {
        guard !isStartPage, webView.bounds.width > 10, webView.bounds.height > 10 else { return }
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { [weak self] img, _ in
            if let img = img { DispatchQueue.main.async { self?.snapshot = img } }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = isMobileMode ? .mobile : .desktop
        preferences.allowsContentJavaScript = true
        if let url = navigationAction.request.url {
            let isMain = navigationAction.targetFrame?.isMainFrame ?? false
            let host = (url.host ?? "").lowercased()
            if !isMain && isAdBlockerEnabled && AvengerAdBlockerEngine.isAdOrPopupURL(url) {
                DispatchQueue.main.async { self.onBlockedAd?() }
                decisionHandler(.cancel, preferences); return
            }
            if isMain && isPopUpBlockerEnabled && AvengerAdBlockerEngine.isAdOrPopupURL(url) && host != lastUserEnteredHost {
                DispatchQueue.main.async { self.onBlockedPopup?(host.isEmpty ? "Ad redirect" : host) }
                decisionHandler(.cancel, preferences); return
            }
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !isMobileMode { webView.evaluateJavaScript(AvengerDesktopSpoof.spoofJS, completionHandler: nil) }
        webView.evaluateJavaScript(AvengerProtectionScripts.fullscreenBridgeJS, completionHandler: nil)
        if isPopUpBlockerEnabled { webView.evaluateJavaScript(AvengerProtectionScripts.popUpBlockerJS, completionHandler: nil) }
        if isAdBlockerEnabled { webView.evaluateJavaScript(AvengerProtectionScripts.adBlockerJS, completionHandler: nil) }
        webView.evaluateJavaScript(AvengerVideoSniffer.videoOverlayJS, completionHandler: nil)
        if isAdaptiveDarkEnabled { webView.evaluateJavaScript(AvengerDarkModeScript.enableJS, completionHandler: nil) }
        guard !isPrivate, !isStartPage, let url = webView.url?.absoluteString else { return }
        let pt = (webView.title ?? "").isEmpty ? displayHost : (webView.title ?? displayHost)
        onRecordHistory?(pt, url)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if isPopUpBlockerEnabled {
            DispatchQueue.main.async { self.onBlockedPopup?(navigationAction.request.url?.host ?? "Pop-up") }
            return nil
        }
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url { webView.load(buildRequest(for: url)) }
        return nil
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isStartPage, !isInWebFullscreen else { return }
        let y = scrollView.contentOffset.y, delta = y - lastScrollY
        if y > 60 && delta > 14 && !isScrolledCompact {
            DispatchQueue.main.async { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { self.isScrolledCompact = true } }
        } else if (delta < -14 || y <= 10) && isScrolledCompact {
            DispatchQueue.main.async { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { self.isScrolledCompact = false } }
        }
        lastScrollY = y
    }
}

// MARK: - Browser Store

final class AvengerBrowserStore: ObservableObject {
    @Published var normalTabs: [AvengerTab] = []
    @Published var privateTabs: [AvengerTab] = []
    @Published var isPrivateMode = false { didSet { bindActiveTabObserver() } }
    @Published var activeNormalTabID: UUID
    @Published var activePrivateTabID: UUID
    @Published var startPageSection: AvengerStartSection = .favorites
    @Published var favorites: [AvengerFavorite] = [] { didSet { save(favorites, key: Keys.favorites) } }
    @Published var history: [AvengerHistoryEntry] = [] { didSet { save(history, key: Keys.history) } }
    @Published var readingList: [AvengerReadingItem] = [] { didSet { save(readingList, key: Keys.readingList) } }
    @Published var adaptiveDarkMode: Bool {
        didSet { UserDefaults.standard.set(adaptiveDarkMode, forKey: Keys.adaptiveDark); allTabs.forEach { $0.applyAdaptiveDarkMode(adaptiveDarkMode) } }
    }
    @Published var isMobileMode = false {
        didSet { allTabs.forEach { $0.applyMobileMode(isMobileMode) } }
    }
    @Published var isAdBlockerEnabled: Bool {
        didSet { UserDefaults.standard.set(isAdBlockerEnabled, forKey: Keys.adBlocker); allTabs.forEach { $0.updateProtectionSettings(adBlocker: isAdBlockerEnabled, popUpBlocker: isPopUpBlockerEnabled) } }
    }
    @Published var isPopUpBlockerEnabled: Bool {
        didSet { UserDefaults.standard.set(isPopUpBlockerEnabled, forKey: Keys.popUpBlocker); allTabs.forEach { $0.updateProtectionSettings(adBlocker: isAdBlockerEnabled, popUpBlocker: isPopUpBlockerEnabled) } }
    }
    @Published var showWhatsNewCard: Bool { didSet { UserDefaults.standard.set(showWhatsNewCard, forKey: Keys.whatsNew) } }
    @Published var showAllFavorites = true
    @Published var showVideoResolutionPicker = false
    @Published var blockedAdsCount = 0
    @Published var blockedPopupsCount = 0
    @Published var popupToastMessage: String?

    private var activeTabCancellable: AnyCancellable?
    private var toastWork: DispatchWorkItem?
    private var allTabs: [AvengerTab] { normalTabs + privateTabs }

    private enum Keys {
        static let favorites = "avenger_favorites_v2", history = "avenger_history_v2", readingList = "avenger_reading_list_v2"
        static let adaptiveDark = "avenger_adaptive_dark_v2", whatsNew = "avenger_whats_new_v2"
        static let adBlocker = "avenger_ad_blocker_v1", popUpBlocker = "avenger_popup_blocker_v1"
    }

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let dark = UserDefaults.standard.bool(forKey: Keys.adaptiveDark)
        let wn = UserDefaults.standard.object(forKey: Keys.whatsNew) as? Bool ?? true
        let ad = UserDefaults.standard.object(forKey: Keys.adBlocker) as? Bool ?? true
        let pop = UserDefaults.standard.object(forKey: Keys.popUpBlocker) as? Bool ?? true
        self.adaptiveDarkMode = dark; self.showWhatsNewCard = wn; self.isAdBlockerEnabled = ad; self.isPopUpBlockerEnabled = pop; self.isMobileMode = false
        AvengerAdBlockerEngine.shared.prepareRuleList { _ in }

        let n0 = AvengerTab(isPrivate: false, adaptiveDark: dark, isMobileMode: false, adBlocker: ad, popUpBlocker: pop)
        let p0 = AvengerTab(isPrivate: true, adaptiveDark: dark, isMobileMode: false, adBlocker: ad, popUpBlocker: pop)
        self.normalTabs = [n0]; self.privateTabs = [p0]; self.activeNormalTabID = n0.id; self.activePrivateTabID = p0.id
        loadStoredData(); attachCallbacks(to: n0); attachCallbacks(to: p0); bindActiveTabObserver()
    }

    var currentTabs: [AvengerTab] { isPrivateMode ? privateTabs : normalTabs }
    var activeTab: AvengerTab {
        isPrivateMode
            ? (privateTabs.first(where: { $0.id == activePrivateTabID }) ?? privateTabs[0])
            : (normalTabs.first(where: { $0.id == activeNormalTabID }) ?? normalTabs[0])
    }

    private func bindActiveTabObserver() {
        activeTabCancellable = activeTab.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func attachCallbacks(to tab: AvengerTab) {
        if !tab.isPrivate { tab.onRecordHistory = { [weak self] t, u in DispatchQueue.main.async { self?.recordHistory(title: t, url: u) } } }
        tab.onOpenVideoPicker = { [weak self] in DispatchQueue.main.async { self?.showVideoResolutionPicker = true } }
        tab.onBlockedAd = { [weak self] in DispatchQueue.main.async { self?.blockedAdsCount += 1 } }
        tab.onBlockedPopup = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.blockedPopupsCount += 1
                self.toastWork?.cancel()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { self.popupToastMessage = "Blocked pop-up" }
                let w = DispatchWorkItem { [weak self] in withAnimation { self?.popupToastMessage = nil } }
                self.toastWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: w)
            }
        }
    }

    func selectTab(_ tab: AvengerTab) { if isPrivateMode { activePrivateTabID = tab.id } else { activeNormalTabID = tab.id }; bindActiveTabObserver() }

    @discardableResult
    func createNewTab(inPrivate: Bool? = nil) -> AvengerTab {
        let priv = inPrivate ?? isPrivateMode
        let t = AvengerTab(isPrivate: priv, adaptiveDark: adaptiveDarkMode, isMobileMode: isMobileMode, adBlocker: isAdBlockerEnabled, popUpBlocker: isPopUpBlockerEnabled)
        attachCallbacks(to: t)
        if priv { privateTabs.append(t); activePrivateTabID = t.id } else { normalTabs.append(t); activeNormalTabID = t.id }
        bindActiveTabObserver(); return t
    }

    func closeTab(_ tab: AvengerTab) {
        if tab.isPrivate {
            privateTabs.removeAll { $0.id == tab.id }
            if privateTabs.isEmpty { _ = createNewTab(inPrivate: true) } else if activePrivateTabID == tab.id { activePrivateTabID = privateTabs.last!.id }
        } else {
            normalTabs.removeAll { $0.id == tab.id }
            if normalTabs.isEmpty { _ = createNewTab(inPrivate: false) } else if activeNormalTabID == tab.id { activeNormalTabID = normalTabs.last!.id }
        }
        bindActiveTabObserver()
    }

    func closeAllCurrentTabs() {
        if isPrivateMode { privateTabs.removeAll(); _ = createNewTab(inPrivate: true) }
        else { normalTabs.removeAll(); _ = createNewTab(inPrivate: false) }
    }

    func addFavorite(title: String, url: String) {
        let colors = ["#00A884", "#E91E63", "#FF6B00", "#1E88E5", "#F9A825", "#8E24AA", "#455A64", "#D81B60"]
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.lowercased().hasPrefix("http://") && !u.lowercased().hasPrefix("https://") { u = "https://\(u)" }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites.append(.init(title: t.isEmpty ? u : t, url: u, colorHex: colors[favorites.count % colors.count]))
    }
    func removeFavorite(_ item: AvengerFavorite) { favorites.removeAll { $0.id == item.id } }
    func addToReadingList(title: String, url: String) {
        guard !url.isEmpty else { return }
        readingList.removeAll { $0.url == url }
        readingList.insert(.init(title: title.isEmpty ? url : title, url: url, addedDate: Date()), at: 0)
    }
    func removeFromReadingList(_ item: AvengerReadingItem) { readingList.removeAll { $0.id == item.id } }
    func recordHistory(title: String, url: String) {
        guard !url.isEmpty, url != "about:blank", history.first?.url != url else { return }
        history.insert(.init(title: title, url: url, date: Date()), at: 0)
        if history.count > 200 { history = Array(history.prefix(200)) }
    }
    func clearHistory() { history.removeAll() }

    private func loadStoredData() {
        if let d = UserDefaults.standard.data(forKey: Keys.favorites), let v = try? JSONDecoder().decode([AvengerFavorite].self, from: d), !v.isEmpty { favorites = v }
        else {
            favorites = [
                .init(title: "Google", url: "https://www.google.com", colorHex: "#1E88E5"),
                .init(title: "YouTube", url: "https://www.youtube.com", colorHex: "#E91E63"),
                .init(title: "GitHub", url: "https://github.com", colorHex: "#2D333B"),
                .init(title: "Wikipedia", url: "https://www.wikipedia.org", colorHex: "#546E7A"),
                .init(title: "123Apps", url: "https://123apps.com", colorHex: "#29B6F6"),
                .init(title: "TinyWow", url: "https://tinywow.com", colorHex: "#3949AB"),
                .init(title: "Instagram", url: "https://www.instagram.com", colorHex: "#D81B60"),
                .init(title: "ChatGPT", url: "https://chatgpt.com", colorHex: "#00A884")
            ]
        }
        if let d = UserDefaults.standard.data(forKey: Keys.history), let v = try? JSONDecoder().decode([AvengerHistoryEntry].self, from: d) { history = v }
        if let d = UserDefaults.standard.data(forKey: Keys.readingList), let v = try? JSONDecoder().decode([AvengerReadingItem].self, from: d) { readingList = v }
    }
    private func save<T: Encodable>(_ val: T, key: String) { if let d = try? JSONEncoder().encode(val) { UserDefaults.standard.set(d, forKey: key) } }
}

// MARK: - Settings Sheet

private struct AvengerSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: AvengerBrowserStore
    @ObservedObject var downloadManager: AvengerDownloadManager

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Ad & Pop-Up Protection"),
                        footer: Text("Ad Blocker blocks website banners, trackers, video ads, and YouTube ads. Pop-Up Blocker blocks 100% of pop-up windows, pop-unders, and invisible overlay traps.")) {
                    Toggle(isOn: $vm.isAdBlockerEnabled) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Ad Blocker").fontWeight(.semibold)
                                Text(vm.isAdBlockerEnabled ? "Active on all sites & YouTube" : "Disabled").font(.caption).foregroundColor(.secondary)
                            }
                        } icon: { Image(systemName: "shield.lefthalf.filled").foregroundColor(vm.isAdBlockerEnabled ? .green : .secondary) }
                    }
                    Toggle(isOn: $vm.isPopUpBlockerEnabled) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("100% Pop-Up & Redirect Blocker").fontWeight(.semibold)
                                Text(vm.isPopUpBlockerEnabled ? "Blocking all pop-up sites & overlays" : "Disabled").font(.caption).foregroundColor(.secondary)
                            }
                        } icon: { Image(systemName: "hand.raised.fill").foregroundColor(vm.isPopUpBlockerEnabled ? .blue : .secondary) }
                    }
                    HStack { Text("Ads Blocked"); Spacer(); Text("\(vm.blockedAdsCount)").fontWeight(.semibold).foregroundColor(.green) }
                    HStack { Text("Pop-Ups Blocked"); Spacer(); Text("\(vm.blockedPopupsCount)").fontWeight(.semibold).foregroundColor(.blue) }
                }
                Section(header: Text("Browsing & Video")) {
                    Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode (Off = Desktop PC Default)", systemImage: "iphone") }
                    Toggle(isOn: $vm.adaptiveDarkMode) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
                    Toggle(isOn: $downloadManager.turboModeEnabled) { Label("Turbo 4x Video Download", systemImage: "bolt.fill") }
                    HStack { Label("Full-Screen Video (YouTube & All Sites)", systemImage: "arrow.up.left.and.arrow.down.right"); Spacer(); Text("Enabled").font(.caption.bold()).foregroundColor(.green) }
                }
                Section(header: Text("Maintenance")) {
                    Button(role: .destructive) { vm.clearHistory() } label: { Label("Clear Browsing History", systemImage: "trash") }
                    Button { vm.blockedAdsCount = 0; vm.blockedPopupsCount = 0 } label: { Label("Reset Blocked Counters", systemImage: "arrow.counterclockwise") }
                }
            }
            .navigationTitle("Browser Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: - UIKit Bridges

private struct AvengerWebViewContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.backgroundColor = .clear; attach(webView, to: v); return v }
    func updateUIView(_ uiView: UIView, context: Context) {
        if uiView.subviews.first !== webView { uiView.subviews.forEach { $0.removeFromSuperview() }; attach(webView, to: uiView) }
    }
    private func attach(_ wv: WKWebView, to c: UIView) {
        wv.removeFromSuperview(); wv.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(wv)
        NSLayoutConstraint.activate([wv.topAnchor.constraint(equalTo: c.topAnchor), wv.bottomAnchor.constraint(equalTo: c.bottomAnchor), wv.leadingAnchor.constraint(equalTo: c.leadingAnchor), wv.trailingAnchor.constraint(equalTo: c.trailingAnchor)])
    }
}

private struct AvengerAddressField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var placeholder: String
    var onCommit: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.delegate = context.coordinator; tf.textColor = .white; tf.tintColor = .systemBlue
        tf.font = .systemFont(ofSize: 16); tf.keyboardType = .webSearch; tf.returnKeyType = .go
        tf.autocapitalizationType = .none; tf.autocorrectionType = .no; tf.clearButtonMode = .whileEditing
        tf.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.6)])
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return tf
    }
    func updateUIView(_ tf: UITextField, context: Context) {
        if tf.text != text { tf.text = text }
        if isFocused && !tf.isFirstResponder { DispatchQueue.main.async { tf.becomeFirstResponder() } }
        else if !isFocused && tf.isFirstResponder { DispatchQueue.main.async { tf.resignFirstResponder() } }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var p: AvengerAddressField; init(_ p: AvengerAddressField) { self.p = p }
        @objc func changed(_ tf: UITextField) { p.text = tf.text ?? "" }
        func textFieldDidBeginEditing(_ tf: UITextField) { DispatchQueue.main.async { if !self.p.isFocused { self.p.isFocused = true }; tf.selectAll(nil) } }
        func textFieldDidEndEditing(_ tf: UITextField) { DispatchQueue.main.async { if self.p.isFocused { self.p.isFocused = false } } }
        func textFieldShouldReturn(_ tf: UITextField) -> Bool { p.onCommit(); tf.resignFirstResponder(); return true }
    }
}

private struct AvengerShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

private struct AvengerFileExportPicker: UIViewControllerRepresentable {
    let fileURL: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true); p.shouldShowFileExtensions = true; return p
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
}

private struct AvengerVideoPlayerSheet: UIViewControllerRepresentable {
    let fileURL: URL
    final class Coordinator { var server: AvengerLocalTSServer?; deinit { server?.stop() } }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let vc = AVPlayerViewController()
        let isTS = AvengerMediaValidator.inspectFile(at: fileURL) == .mpegTS || fileURL.pathExtension.lowercased() == "ts"
        var url = fileURL
        if isTS { let srv = AvengerLocalTSServer(); if let hls = srv.start(for: fileURL) { context.coordinator.server = srv; url = hls } }
        let player = AVPlayer(url: url); vc.player = player; player.play()
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        vc.player?.pause(); vc.player = nil; coordinator.server?.stop(); coordinator.server = nil
    }
}

// MARK: - Video Resolution Picker & Downloads Sheets

private struct AvengerVideoResolutionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tab: AvengerTab
    @ObservedObject var downloadManager: AvengerDownloadManager
    var onOpenDownloads: () -> Void

    @State private var options: [AvengerDetectedVideo] = []
    @State private var isResolving = true
    @State private var manualURL = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { Task { await refreshVideos() } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.clockwise.circle.fill").font(.title2).foregroundColor(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Refresh Video List (Skip Ad)").font(.subheadline.bold()).foregroundColor(.primary)
                                Text("Tap after an ad finishes to capture the real video").font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if isResolving { ProgressView() }
                        }
                    }
                    Toggle(isOn: $downloadManager.turboModeEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Turbo 4x Speed").font(.subheadline.bold())
                            Text(downloadManager.turboModeEnabled ? "4 parallel chunks (auto-fallback if blocked)" : "Stealth Anti-Block Mode (best for resume)")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }

                if isResolving {
                    HStack(spacing: 12) { ProgressView(); Text("Scanning resolutions...").font(.subheadline).foregroundColor(.secondary) }
                } else if options.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No direct video captured yet.").font(.headline)
                        Text("Play the real video for 2 seconds, then tap Refresh above.").font(.subheadline).foregroundColor(.secondary)
                    }.padding(.vertical, 4)
                } else {
                    Section(header: Text("Select Resolution")) {
                        ForEach(options) { opt in
                            Button {
                                downloadManager.startDownload(option: opt, webView: tab.webView)
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenDownloads() }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundColor(opt.isLikelyAd ? .orange : .blue)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(opt.qualityLabel).font(.headline).foregroundColor(.primary)
                                            if opt.isLikelyAd {
                                                Text("Ad?").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.orange.opacity(0.25))).foregroundColor(.orange)
                                            }
                                        }
                                        HStack(spacing: 8) {
                                            Text(opt.format).font(.caption.bold()).foregroundColor(.blue)
                                            let dur = avengerFormatDuration(opt.durationSeconds)
                                            if !dur.isEmpty { Text(dur).font(.caption.bold()).foregroundColor(.green) }
                                            if let b = opt.estimatedBytes, b > 0 { Text(avengerFormatBytes(b)).font(.caption).foregroundColor(.secondary) }
                                            Text(opt.title).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                            }
                        }
                    }
                }

                Section(header: Text("Direct Video Link")) {
                    HStack {
                        TextField("Paste .mp4 or .m3u8 URL", text: $manualURL).keyboardType(.URL).autocapitalization(.none).autocorrectionDisabled()
                        Button("Download") {
                            let c = manualURL.trimmingCharacters(in: .whitespacesAndNewlines); guard !c.isEmpty else { return }
                            downloadManager.startDownload(option: .init(title: tab.title, url: c, qualityLabel: "Direct Link", format: c.lowercased().contains(".m3u8") ? "HLS" : "MP4", referer: tab.urlString, sortScore: 700, estimatedBytes: nil), webView: tab.webView)
                            dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenDownloads() }
                        }.disabled(manualURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("Download Video").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { Task { await refreshVideos() } } label: { Image(systemName: "arrow.clockwise") }
                    Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenDownloads() } } label: { Image(systemName: "arrow.down.circle") }
                }
            }
            .refreshable { await refreshVideos() }
            .task { isResolving = true; options = await downloadManager.resolveOptions(from: tab.detectedVideos, webView: tab.webView); isResolving = false }
        }
    }

    private func refreshVideos() async {
        isResolving = true
        await MainActor.run { tab.refreshDetectedVideos() }
        try? await Task.sleep(nanoseconds: 650_000_000)
        options = await downloadManager.resolveOptions(from: tab.detectedVideos, webView: tab.webView)
        isResolving = false
    }
}

private struct AvengerDownloadsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var downloadManager: AvengerDownloadManager
    var onOpenSourcePage: (String) -> Void
    @State private var exportItem: AvengerExportURL?
    @State private var playItem: AvengerExportURL?

    var body: some View {
        NavigationStack {
            List {
                if !downloadManager.isNetworkOnline {
                    Label("Offline — downloads will auto-resume when network returns.", systemImage: "wifi.slash")
                        .font(.caption).foregroundColor(.orange)
                }
                if downloadManager.items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle").font(.largeTitle).foregroundColor(.secondary)
                        Text("No Downloads Yet").font(.headline)
                    }.frame(maxWidth: .infinity).padding(.vertical, 32).listRowBackground(Color.clear)
                } else {
                    ForEach(downloadManager.items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.headline).lineLimit(2)
                                    Text("\(item.qualityLabel) • \(item.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                statusIcon(item)
                            }
                            if item.status == .downloading || item.status == .merging {
                                ProgressView(value: item.progress).tint(.blue)
                                HStack {
                                    Text(item.statusNote ?? "\(avengerFormatBytes(item.downloadedBytes)) / \(item.totalBytes > 0 ? avengerFormatBytes(item.totalBytes) : "...")").font(.caption2).foregroundColor(.secondary).lineLimit(1)
                                    Spacer()
                                    if item.status == .downloading { Text(avengerFormatSpeed(item.speedBytesPerSec)).font(.caption2.bold()).foregroundColor(.blue) }
                                }
                                if item.status == .downloading {
                                    HStack(spacing: 10) {
                                        Button { downloadManager.pauseDownload(item.id) } label: { Label("Pause", systemImage: "pause.fill").font(.caption.bold()) }.buttonStyle(.bordered)
                                        Button(role: .destructive) { downloadManager.cancelDownload(item.id) } label: { Label("Cancel", systemImage: "xmark").font(.caption.bold()) }.buttonStyle(.bordered)
                                    }
                                }
                            } else if [.paused, .waitingForNetwork, .failed, .cancelled].contains(item.status) {
                                if item.progress > 0 { ProgressView(value: item.progress).tint(.orange) }
                                if let n = item.statusNote { Text(n).font(.caption).foregroundColor(.orange) }
                                if let e = item.errorMessage { Text(e).font(.caption2).foregroundColor(.red) }
                                HStack(spacing: 10) {
                                    Button { downloadManager.resumeDownload(item.id) } label: { Label("Resume", systemImage: "play.fill").font(.caption.bold()) }.buttonStyle(.borderedProminent)
                                    if !item.refererURL.isEmpty {
                                        Button { dismiss(); onOpenSourcePage(item.refererURL) } label: { Label("Refresh Link", systemImage: "arrow.clockwise").font(.caption.bold()) }.buttonStyle(.bordered)
                                    }
                                    Spacer()
                                    if item.downloadedBytes > 0 { Text("\(avengerFormatBytes(item.downloadedBytes)) saved").font(.caption2).foregroundColor(.secondary) }
                                }
                            } else if item.status == .completed {
                                HStack(spacing: 10) {
                                    Button { playItem = AvengerExportURL(url: downloadManager.fileURL(for: item)) } label: { Label("Play", systemImage: "play.fill").font(.caption.bold()) }.buttonStyle(.borderedProminent)
                                    Button { exportItem = AvengerExportURL(url: downloadManager.fileURL(for: item)) } label: { Label("Save to Files", systemImage: "folder.badge.plus").font(.caption.bold()) }.buttonStyle(.bordered)
                                    Spacer()
                                    if item.totalBytes > 0 { Text(avengerFormatBytes(item.totalBytes)).font(.caption).foregroundColor(.secondary) }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        .swipeActions { Button(role: .destructive) { downloadManager.deleteDownload(item) } label: { Label("Delete", systemImage: "trash") } }
                    }
                }
            }
            .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $exportItem) { AvengerFileExportPicker(fileURL: $0.url) }
            .sheet(item: $playItem) { AvengerVideoPlayerSheet(fileURL: $0.url) }
        }
    }

    @ViewBuilder private func statusIcon(_ item: AvengerDownloadTaskItem) -> some View {
        switch item.status {
        case .downloading: Text("\(Int(item.progress * 100))%").font(.caption.bold()).foregroundColor(.blue)
        case .paused: Image(systemName: "pause.circle.fill").foregroundColor(.orange)
        case .waitingForNetwork: Image(systemName: "wifi.exclamationmark").foregroundColor(.orange)
        case .merging: Text("Finalizing").font(.caption.bold()).foregroundColor(.orange)
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
        case .cancelled: Text("Cancelled").font(.caption).foregroundColor(.secondary)
        }
    }
}

// MARK: - Start Page & Tab Switcher Views

private struct AvengerStartWallpaper: View {
    var isPrivate: Bool
    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: isPrivate ? [Color(avengerHex: "#1C1F2B"), Color(avengerHex: "#12141C")] : [Color(avengerHex: "#D6A3AD"), Color(avengerHex: "#452336"), Color(avengerHex: "#4B5D6B")],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Path { p in
                    p.move(to: .init(x: g.size.width * 0.72, y: 0)); p.addLine(to: .init(x: g.size.width, y: 0))
                    p.addLine(to: .init(x: g.size.width, y: g.size.height)); p.addLine(to: .init(x: g.size.width * 0.18, y: g.size.height)); p.closeSubpath()
                }.fill(LinearGradient(colors: isPrivate ? [Color(avengerHex: "#2C3245").opacity(0.6), Color(avengerHex: "#181C26").opacity(0.9)] : [Color(avengerHex: "#3B1F30").opacity(0.85), Color(avengerHex: "#5A6C7A").opacity(0.75)], startPoint: .top, endPoint: .bottom))
            }
        }.ignoresSafeArea()
    }
}

private struct AvengerFavoriteTile: View {
    let item: AvengerFavorite
    var size: CGFloat = 68
    private var favURL: URL? { URL(string: item.url)?.host.flatMap { URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\($0)") } }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Color(avengerHex: item.colorHex))
            if let u = favURL {
                AsyncImage(url: u) { phase in
                    if case .success(let img) = phase {
                        ZStack { RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Color.white); img.resizable().scaledToFit().frame(width: size * 0.62, height: size * 0.62) }
                    } else { monogram }
                }
            } else { monogram }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .shadow(color: Color.black.opacity(0.22), radius: 5, x: 0, y: 3)
    }
    private var monogram: some View {
        Text(String(item.title.prefix(1)).uppercased()).font(.system(size: size * 0.45, weight: .semibold, design: .rounded)).foregroundColor(.white)
    }
}

private struct AvengerStartPageView: View {
    @ObservedObject var vm: AvengerBrowserStore
    @ObservedObject var downloadManager: AvengerDownloadManager
    var onOpenURL: (String) -> Void
    var onAddFavoriteTap: () -> Void
    var onOpenSettings: () -> Void
    var onSaveToFiles: (URL) -> Void
    var onPlayVideo: (URL) -> Void

    @State private var historySearch = ""
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)

    var body: some View {
        ZStack {
            AvengerStartWallpaper(isPrivate: vm.isPrivateMode)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        ForEach(AvengerStartSection.allCases, id: \.self) { sec in
                            Button { withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { vm.startPageSection = sec } } label: {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: sec.iconName).font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                                        .frame(maxWidth: .infinity).frame(height: 38)
                                        .background(Capsule().fill(vm.startPageSection == sec ? Color.black.opacity(0.28) : Color.clear))
                                    if sec == .downloads && downloadManager.activeCount > 0 {
                                        Circle().fill(Color.blue).frame(width: 8, height: 8).offset(x: -8, y: 6)
                                    }
                                }
                            }
                        }
                    }.padding(4).avengerGlassCapsule()

                    Button(action: onOpenSettings) {
                        Image(systemName: vm.isAdBlockerEnabled ? "shield.lefthalf.filled" : "gearshape.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(vm.isAdBlockerEnabled ? .green : .white)
                            .frame(width: 44, height: 44).avengerGlassCircle()
                    }
                }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        switch vm.startPageSection {
                        case .favorites: favoritesView
                        case .bookmarks: bookmarksView
                        case .readingList: readingListView
                        case .history: historyView
                        case .downloads: downloadsView
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 110)
                }
            }
        }
    }

    private var favoritesView: some View {
        VStack(alignment: .leading, spacing: 22) {
            if vm.showWhatsNewCard {
                ZStack(alignment: .topTrailing) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("What's New in Browser").font(.system(size: 21, weight: .bold)).foregroundColor(.white).frame(maxWidth: .infinity)
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: "circle.lefthalf.filled").font(.title2).foregroundColor(.blue)
                                .frame(width: 38, height: 38).background(Circle().fill(Color.blue.opacity(0.25)))
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Adaptive Dark Mode").font(.headline).foregroundColor(.white)
                                    Spacer()
                                    Toggle("", isOn: $vm.adaptiveDarkMode).labelsHidden().tint(.blue)
                                }
                                Text("Automatically apply a dark appearance to websites that don't provide their own.")
                                    .font(.subheadline).foregroundColor(Color.white.opacity(0.75))
                            }
                        }
                    }
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.ultraThinMaterial).overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.28))))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8))

                    Button { withAnimation { vm.showWhatsNewCard = false } } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Color.black.opacity(0.7), Color.white.opacity(0.75))
                    }.padding(12)
                }
            }

            HStack {
                Text(vm.isPrivateMode ? "Private Favorites" : "Favorites").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
                Spacer()
                Button(action: onAddFavoriteTap) { Image(systemName: "plus.circle.fill").font(.system(size: 18)).foregroundColor(Color.white.opacity(0.85)) }.padding(.trailing, 8)
                Button { withAnimation { vm.showAllFavorites.toggle() } } label: {
                    HStack(spacing: 4) {
                        Text(vm.showAllFavorites ? "Show Less" : "Show More").font(.system(size: 15, weight: .semibold))
                        Image(systemName: vm.showAllFavorites ? "chevron.down" : "chevron.right").font(.system(size: 12, weight: .bold))
                    }.foregroundColor(Color.white.opacity(0.92))
                }
            }

            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(vm.showAllFavorites ? vm.favorites : Array(vm.favorites.prefix(8))) { item in
                    Button { onOpenURL(item.url) } label: {
                        VStack(spacing: 7) {
                            AvengerFavoriteTile(item: item, size: 68)
                            Text(item.title).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white)
                                .lineLimit(2).multilineTextAlignment(.center).frame(height: 32, alignment: .top)
                        }
                    }
                    .contextMenu {
                        Button { onOpenURL(item.url) } label: { Label("Open", systemImage: "safari") }
                        Button(role: .destructive) { vm.removeFavorite(item) } label: { Label("Remove Favorite", systemImage: "trash") }
                    }
                }
            }
        }
    }

    private var bookmarksView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Bookmarks").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
                Spacer()
                Button(action: onAddFavoriteTap) { Label("Add", systemImage: "plus").font(.subheadline.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avengerGlassCapsule() }
            }
            glassBox {
                if vm.favorites.isEmpty { emptyMsg("No bookmarks yet.") }
                else {
                    ForEach(vm.favorites) { item in
                        HStack(spacing: 12) {
                            AvengerFavoriteTile(item: item, size: 36)
                            VStack(alignment: .leading) { Text(item.title).font(.subheadline.bold()).foregroundColor(.white); Text(item.url).font(.caption).foregroundColor(Color.white.opacity(0.65)).lineLimit(1) }
                            Spacer()
                            Button { vm.removeFavorite(item) } label: { Image(systemName: "trash").foregroundColor(Color.white.opacity(0.6)) }
                        }.padding(.vertical, 6).contentShape(Rectangle()).onTapGesture { onOpenURL(item.url) }
                        if item.id != vm.favorites.last?.id { Divider().background(Color.white.opacity(0.15)) }
                    }
                }
            }
        }
    }

    private var readingListView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reading List").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
            glassBox {
                if vm.readingList.isEmpty { emptyMsg("Save pages from the page menu to read later.") }
                else {
                    ForEach(vm.readingList) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "eyeglasses").foregroundColor(.white)
                            VStack(alignment: .leading) { Text(item.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1); Text(item.url).font(.caption).foregroundColor(Color.white.opacity(0.65)).lineLimit(1) }
                            Spacer()
                            Button { vm.removeFromReadingList(item) } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Color.white.opacity(0.55)) }
                        }.padding(.vertical, 6).contentShape(Rectangle()).onTapGesture { onOpenURL(item.url) }
                        if item.id != vm.readingList.last?.id { Divider().background(Color.white.opacity(0.15)) }
                    }
                }
            }
        }
    }

    private var historyView: some View {
        let filtered = historySearch.isEmpty ? vm.history : vm.history.filter { $0.title.localizedCaseInsensitiveContains(historySearch) || $0.url.localizedCaseInsensitiveContains(historySearch) }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("History").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
                Spacer()
                if !vm.history.isEmpty { Button("Clear") { vm.clearHistory() }.font(.subheadline.bold()).foregroundColor(.red).padding(.horizontal, 12).padding(.vertical, 6).avengerGlassCapsule() }
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(Color.white.opacity(0.7))
                TextField("Search History", text: $historySearch).foregroundColor(.white)
                if !historySearch.isEmpty { Button { historySearch = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Color.white.opacity(0.6)) } }
            }.padding(.horizontal, 14).padding(.vertical, 10).avengerGlassCapsule(darkTint: true)

            glassBox {
                if filtered.isEmpty { emptyMsg("No history entries.") }
                else {
                    ForEach(filtered) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "clock").foregroundColor(Color.white.opacity(0.75))
                            VStack(alignment: .leading) {
                                Text(item.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1)
                                Text("\(item.url) • \(item.date.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundColor(Color.white.opacity(0.65)).lineLimit(1)
                            }
                            Spacer()
                        }.padding(.vertical, 6).contentShape(Rectangle()).onTapGesture { onOpenURL(item.url) }
                        if item.id != filtered.last?.id { Divider().background(Color.white.opacity(0.15)) }
                    }
                }
            }
        }
    }

    private var downloadsView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Downloads").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
            glassBox {
                if downloadManager.items.isEmpty { emptyMsg("No downloaded videos yet.") }
                else {
                    ForEach(downloadManager.items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1)
                                    Text("\(item.qualityLabel) • \(item.totalBytes > 0 ? avengerFormatBytes(item.totalBytes) : item.status.rawValue.capitalized)").font(.caption).foregroundColor(Color.white.opacity(0.7))
                                }
                                Spacer()
                                Button { downloadManager.deleteDownload(item) } label: { Image(systemName: "trash").foregroundColor(Color.white.opacity(0.65)) }
                            }
                            if item.status == .downloading || item.status == .merging {
                                ProgressView(value: item.progress).tint(.blue)
                                HStack {
                                    Text("\(Int(item.progress * 100))% • \(avengerFormatSpeed(item.speedBytesPerSec))").font(.caption2).foregroundColor(Color.white.opacity(0.8))
                                    Spacer()
                                    if item.status == .downloading { Button("Pause") { downloadManager.pauseDownload(item.id) }.font(.caption2.bold()).foregroundColor(.orange) }
                                    Button("Cancel") { downloadManager.cancelDownload(item.id) }.font(.caption2.bold()).foregroundColor(.red)
                                }
                            } else if [.paused, .waitingForNetwork, .failed].contains(item.status) {
                                HStack(spacing: 10) {
                                    Button { downloadManager.resumeDownload(item.id) } label: { Label("Resume", systemImage: "play.fill").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(Color.blue)) }
                                    if !item.refererURL.isEmpty { Button { onOpenURL(item.refererURL) } label: { Label("Refresh Link", systemImage: "arrow.clockwise").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avengerGlassCapsule() } }
                                }
                            } else if item.status == .completed {
                                HStack(spacing: 10) {
                                    Button { onPlayVideo(downloadManager.fileURL(for: item)) } label: { Label("Play", systemImage: "play.fill").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(Color.blue)) }
                                    Button { onSaveToFiles(downloadManager.fileURL(for: item)) } label: { Label("Save to Files", systemImage: "folder.badge.plus").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avengerGlassCapsule() }
                                }
                            }
                        }.padding(.vertical, 6)
                        if item.id != downloadManager.items.last?.id { Divider().background(Color.white.opacity(0.15)) }
                    }
                }
            }
        }
    }

    private func glassBox<C: View>(@ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.ultraThinMaterial).overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.28))))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
    }
    private func emptyMsg(_ s: String) -> some View { Text(s).font(.subheadline).foregroundColor(Color.white.opacity(0.7)).frame(maxWidth: .infinity).padding(.vertical, 20) }
}

private struct AvengerTabSwitcherView: View {
    @ObservedObject var vm: AvengerBrowserStore
    @Binding var isPresented: Bool
    var onOpenDownloads: () -> Void
    var onOpenSettings: () -> Void
    @State private var isSearching = false
    @State private var query = ""

    private var filtered: [AvengerTab] {
        query.isEmpty ? vm.currentTabs : vm.currentTabs.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.urlString.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(avengerHex: "#2D3642"), Color(avengerHex: "#181E25")], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if isSearching {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundColor(Color.white.opacity(0.75))
                            TextField("Search Tabs", text: $query).foregroundColor(.white)
                            Button { withAnimation { query = ""; isSearching = false } } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Color.white.opacity(0.7)) }
                        }.padding(.horizontal, 14).frame(height: 46).avengerGlassCapsule()
                    } else {
                        Button { withAnimation { isSearching = true } } label: { Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .semibold)).foregroundColor(.white).frame(width: 46, height: 46).avengerGlassCircle() }
                        Spacer()
                    }
                    Menu {
                        Button { vm.createNewTab(); withAnimation { isPresented = false } } label: { Label("New Tab", systemImage: "plus") }
                        Button { withAnimation { isPresented = false }; onOpenDownloads() } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                        Button { withAnimation { isPresented = false }; onOpenSettings() } label: { Label("Settings (Ad & Pop-Up Blocker)", systemImage: "gearshape") }
                        Divider()
                        Toggle(isOn: $vm.isAdBlockerEnabled) { Label("Ad Blocker", systemImage: "shield.lefthalf.filled") }
                        Toggle(isOn: $vm.isPopUpBlockerEnabled) { Label("100% Pop-Up Blocker", systemImage: "hand.raised.fill") }
                        Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode", systemImage: "iphone") }
                        Toggle(isOn: $vm.adaptiveDarkMode) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
                        Divider()
                        Button(role: .destructive) { vm.closeAllCurrentTabs() } label: { Label("Close All Tabs", systemImage: "xmark.square") }
                    } label: { Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold)).foregroundColor(.white).frame(width: 46, height: 46).avengerGlassCircle() }
                }.padding(.horizontal, 18).padding(.top, 12)

                ScrollView(showsIndicators: false) {
                    if filtered.count == 1, let single = filtered.first {
                        AvengerTabCard(tab: single, vm: vm, selected: single.id == vm.activeTab.id, single: true,
                                       onSelect: { vm.selectTab(single); withAnimation { isPresented = false } },
                                       onClose: { vm.closeTab(single) }).padding(.top, 26).padding(.horizontal, 54)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 22) {
                            ForEach(filtered) { t in
                                AvengerTabCard(tab: t, vm: vm, selected: t.id == vm.activeTab.id, single: false,
                                               onSelect: { vm.selectTab(t); withAnimation { isPresented = false } },
                                               onClose: { vm.closeTab(t) })
                            }
                        }.padding(.top, 22).padding(.horizontal, 18)
                    }
                }.padding(.bottom, 16)

                HStack(spacing: 12) {
                    Button { vm.createNewTab(); withAnimation { isPresented = false } } label: {
                        Image(systemName: "plus").font(.system(size: 22, weight: .semibold)).foregroundColor(.white).frame(width: 50, height: 50).avengerGlassCircle()
                    }
                    HStack(spacing: 0) {
                        Button { withAnimation { vm.isPrivateMode = true } } label: {
                            Text("Private").font(.system(size: 16, weight: .semibold)).foregroundColor(vm.isPrivateMode ? Color.white : Color.white.opacity(0.55))
                                .frame(maxWidth: .infinity).frame(height: 42).background(Capsule().fill(vm.isPrivateMode ? Color.white.opacity(0.22) : Color.clear))
                        }
                        Button { withAnimation { vm.isPrivateMode = false } } label: {
                            Text(vm.normalTabs.count == 1 ? "Start Page" : "\(vm.normalTabs.count) Tabs").font(.system(size: 16, weight: .semibold)).foregroundColor(!vm.isPrivateMode ? Color.white : Color.white.opacity(0.55))
                                .frame(maxWidth: .infinity).frame(height: 42).background(Capsule().fill(!vm.isPrivateMode ? Color.white.opacity(0.22) : Color.clear))
                        }
                    }.padding(4).avengerGlassCapsule(darkTint: true)
                    Button { withAnimation { isPresented = false } } label: {
                        Image(systemName: "checkmark").font(.system(size: 20, weight: .bold)).foregroundColor(.white).frame(width: 50, height: 50).background(Circle().fill(Color.blue))
                    }
                }.padding(.horizontal, 18).padding(.bottom, 16)
            }
        }
    }
}

private struct AvengerTabCard: View {
    @ObservedObject var tab: AvengerTab
    @ObservedObject var vm: AvengerBrowserStore
    let selected: Bool, single: Bool, onSelect: () -> Void, onClose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if tab.isStartPage {
                        ZStack {
                            AvengerStartWallpaper(isPrivate: tab.isPrivate)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Favorites").font(.system(size: single ? 13 : 9, weight: .bold)).foregroundColor(.white)
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) {
                                    ForEach(vm.favorites.prefix(8)) { AvengerFavoriteTile(item: $0, size: single ? 46 : 28) }
                                }
                                Spacer(minLength: 0)
                            }.padding(single ? 14 : 10)
                        }
                    } else if let s = tab.snapshot { Image(uiImage: s).resizable().scaledToFill() }
                    else { ZStack { Color(avengerHex: "#1C2128"); Image(systemName: "globe").font(.title).foregroundColor(Color.white.opacity(0.5)) } }
                }
                .frame(height: single ? 360 : 210).frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(selected ? Color.white.opacity(0.65) : Color.white.opacity(0.18), lineWidth: selected ? 2 : 1))
                Button(action: onClose) { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Color.white, Color.black.opacity(0.55)) }.padding(10)
            }.onTapGesture(perform: onSelect)

            HStack(spacing: 6) {
                Image(systemName: tab.isStartPage ? "square.grid.3x3.fill" : "globe").font(.caption).foregroundColor(Color.white.opacity(0.85))
                Text(tab.isStartPage ? "Start Page" : tab.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1)
            }
        }
    }
}

private struct AvengerAddFavoriteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var title: String
    @State var url: String
    var onSave: (String, String) -> Void
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (e.g. GitHub)", text: $title)
                TextField("Website URL (e.g. github.com)", text: $url).keyboardType(.URL).autocapitalization(.none).autocorrectionDisabled()
            }
            .navigationTitle("Add Favorite").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(title, url); dismiss() }.disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }
    }
}

// MARK: - Main ContentView

struct ContentView: View {
    @StateObject private var vm = AvengerBrowserStore()
    @StateObject private var keyboard = AvengerKeyboardObserver()
    @StateObject private var downloadManager = AvengerDownloadManager()

    @State private var addressText = ""
    @State private var isAddressBarFocused = false
    @State private var showTabSwitcher = false
    @State private var showAddFavoriteSheet = false
    @State private var showShareSheet = false
    @State private var showDownloadsSheet = false
    @State private var showSettingsSheet = false
    @State private var exportFileToFiles: AvengerExportURL?
    @State private var playVideoFile: AvengerExportURL?
    @State private var didFlashRefresh = false

    private var shouldShowCompactPill: Bool {
        !vm.activeTab.isStartPage && !isAddressBarFocused && (keyboard.isVisible || vm.activeTab.isScrolledCompact)
    }

    var body: some View {
        ZStack {
            Group {
                if vm.activeTab.isStartPage {
                    AvengerStartPageView(
                        vm: vm, downloadManager: downloadManager,
                        onOpenURL: { openURL($0) }, onAddFavoriteTap: { showAddFavoriteSheet = true },
                        onOpenSettings: { showSettingsSheet = true },
                        onSaveToFiles: { exportFileToFiles = AvengerExportURL(url: $0) },
                        onPlayVideo: { playVideoFile = AvengerExportURL(url: $0) }
                    )
                } else {
                    ZStack(alignment: .top) {
                        AvengerWebViewContainer(webView: vm.activeTab.webView)
                            .ignoresSafeArea(vm.activeTab.isInWebFullscreen ? .all : .keyboard, edges: vm.activeTab.isInWebFullscreen ? .all : .bottom)
                        if vm.activeTab.isLoading && !vm.activeTab.isInWebFullscreen {
                            ProgressView(value: vm.activeTab.estimatedProgress).progressViewStyle(.linear).tint(.blue)
                        }
                    }
                }
            }

            if let toast = vm.popupToastMessage, !vm.activeTab.isInWebFullscreen, !showTabSwitcher {
                VStack {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised.fill").font(.caption.bold()).foregroundColor(.green)
                        Text(toast).font(.caption.bold()).foregroundColor(.white)
                    }.padding(.horizontal, 14).padding(.vertical, 7).avengerGlassCapsule(darkTint: true).padding(.top, 10)
                    Spacer()
                }.transition(.move(edge: .top).combined(with: .opacity)).allowsHitTesting(false)
            }

            if !showTabSwitcher && !vm.activeTab.isInWebFullscreen {
                VStack(spacing: 8) {
                    Spacer()
                    if !vm.activeTab.isStartPage && !vm.activeTab.detectedVideos.isEmpty && !isAddressBarFocused && !keyboard.isVisible {
                        HStack(spacing: 8) {
                            Spacer()
                            Button { vm.activeTab.enterActiveVideoFullscreen() } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                                    .frame(width: 36, height: 36).avengerGlassCircle(darkTint: true)
                            }
                            Button {
                                vm.activeTab.refreshDetectedVideos()
                                withAnimation { didFlashRefresh = true }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { withAnimation { didFlashRefresh = false } }
                            } label: {
                                Image(systemName: didFlashRefresh ? "checkmark" : "arrow.clockwise").font(.system(size: 14, weight: .bold))
                                    .foregroundColor(didFlashRefresh ? .green : .white).frame(width: 36, height: 36).avengerGlassCircle(darkTint: true)
                            }
                            Button { vm.showVideoResolutionPicker = true } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 16, weight: .bold)).foregroundColor(.blue)
                                    Text("Download Video (\(vm.activeTab.detectedVideos.count))").font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                                }.padding(.horizontal, 14).frame(height: 36).avengerGlassCapsule(darkTint: true)
                            }
                        }.padding(.horizontal, 16).transition(.scale.combined(with: .opacity))
                    }

                    if shouldShowCompactPill {
                        Button {
                            vm.activeTab.isScrolledCompact = false
                            addressText = vm.activeTab.urlString
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { isAddressBarFocused = true }
                        } label: {
                            Text(vm.activeTab.displayHost.isEmpty ? "Search" : vm.activeTab.displayHost)
                                .font(.system(size: 14, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                                .padding(.horizontal, 18).frame(height: 36).avengerGlassCapsule(darkTint: true)
                        }.buttonStyle(.plain).transition(.scale(scale: 0.78).combined(with: .opacity)).padding(.bottom, 10)
                    } else {
                        expandedBottomBar.transition(.move(edge: .bottom).combined(with: .opacity)).padding(.horizontal, 14).padding(.bottom, 8)
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: shouldShowCompactPill)
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isAddressBarFocused)
            }

            if showTabSwitcher {
                AvengerTabSwitcherView(vm: vm, isPresented: $showTabSwitcher,
                                       onOpenDownloads: { showDownloadsSheet = true },
                                       onOpenSettings: { showSettingsSheet = true })
                    .transition(.opacity.combined(with: .scale(scale: 0.96))).zIndex(10)
            }
        }
        .statusBarHidden(vm.activeTab.isInWebFullscreen)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettingsSheet) { AvengerSettingsSheet(vm: vm, downloadManager: downloadManager) }
        .sheet(isPresented: $showAddFavoriteSheet) {
            AvengerAddFavoriteSheet(title: vm.activeTab.isStartPage ? "" : vm.activeTab.title, url: vm.activeTab.isStartPage ? "" : vm.activeTab.urlString) { vm.addFavorite(title: $0, url: $1) }
        }
        .sheet(isPresented: $showShareSheet) { if let u = URL(string: vm.activeTab.urlString) { AvengerShareSheet(items: [u]) } }
        .sheet(isPresented: $vm.showVideoResolutionPicker) { AvengerVideoResolutionSheet(tab: vm.activeTab, downloadManager: downloadManager, onOpenDownloads: { showDownloadsSheet = true }) }
        .sheet(isPresented: $showDownloadsSheet) { AvengerDownloadsSheet(downloadManager: downloadManager, onOpenSourcePage: { openURL($0) }) }
        .sheet(item: $exportFileToFiles) { AvengerFileExportPicker(fileURL: $0.url) }
        .sheet(item: $playVideoFile) { AvengerVideoPlayerSheet(fileURL: $0.url) }
        .alert("Download Complete", isPresented: Binding(get: { downloadManager.promptSaveItem != nil }, set: { if !$0 { downloadManager.promptSaveItem = nil } })) {
            if let item = downloadManager.promptSaveItem {
                Button("Save to Files") {
                    let u = downloadManager.fileURL(for: item); downloadManager.promptSaveItem = nil; showDownloadsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { exportFileToFiles = AvengerExportURL(url: u) }
                }
                Button("Play Video") {
                    let u = downloadManager.fileURL(for: item); downloadManager.promptSaveItem = nil; showDownloadsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { playVideoFile = AvengerExportURL(url: u) }
                }
                Button("Open Downloads") { downloadManager.promptSaveItem = nil; showDownloadsSheet = true }
                Button("Later", role: .cancel) { downloadManager.promptSaveItem = nil }
            }
        } message: {
            if let item = downloadManager.promptSaveItem {
                Text("\"\(item.title)\" (\(item.qualityLabel)) finished downloading. Save it to Files?")
            }
        }
    }

    private var expandedBottomBar: some View {
        HStack(spacing: 10) {
            if !isAddressBarFocused {
                Button { vm.activeTab.goBackOrHome() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold))
                        .foregroundColor(vm.activeTab.isStartPage ? Color.white.opacity(0.35) : Color.white)
                        .frame(width: 48, height: 48).avengerGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }.disabled(vm.activeTab.isStartPage)
            }

            HStack(spacing: 8) {
                if isAddressBarFocused {
                    Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundColor(Color.white.opacity(0.75))
                    AvengerAddressField(text: $addressText, isFocused: $isAddressBarFocused, placeholder: "Search or enter website name", onCommit: submitAddressBar).frame(height: 36)
                } else if vm.activeTab.isStartPage {
                    Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundColor(Color.white.opacity(0.85))
                    Text("Search or enter website name").font(.system(size: 16)).foregroundColor(Color.white.opacity(0.65)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    pageOptionsMenu
                    Text(vm.activeTab.displayHost.isEmpty ? vm.activeTab.urlString : vm.activeTab.displayHost)
                        .font(.system(size: 15.5, weight: .medium)).foregroundColor(.white).lineLimit(1).frame(maxWidth: .infinity)
                    Button {
                        if vm.activeTab.isLoading {
                            vm.activeTab.webView.stopLoading()
                        } else {
                            vm.activeTab.webView.reload()
                        }
                    } label: {
                        Image(systemName: vm.activeTab.isLoading ? "xmark" : "arrow.clockwise").font(.system(size: 14, weight: .semibold)).foregroundColor(Color.white.opacity(0.9)).frame(width: 28, height: 28)
                    }
                }
            }
            .padding(.horizontal, 14).frame(height: 48).avengerGlassCapsule(darkTint: !vm.activeTab.isStartPage || isAddressBarFocused)
            .contentShape(Capsule())
            .onTapGesture { if !isAddressBarFocused { addressText = vm.activeTab.isStartPage ? "" : vm.activeTab.urlString; isAddressBarFocused = true } }

            if isAddressBarFocused {
                Button { isAddressBarFocused = false } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundColor(.white).frame(width: 48, height: 48).avengerGlassCircle(darkTint: true)
                }
            } else {
                Button { vm.activeTab.captureSnapshot(); withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { showTabSwitcher = true } } label: {
                    ZStack {
                        Image(systemName: "square.on.square").font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                        if vm.currentTabs.count > 1 { Text("\(vm.currentTabs.count)").font(.system(size: 9, weight: .bold)).foregroundColor(.white).offset(x: 2, y: 2) }
                    }.frame(width: 48, height: 48).avengerGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }
            }
        }
    }

    private var pageOptionsMenu: some View {
        Menu {
            Section(vm.isMobileMode ? "Mode: Mobile" : "Mode: Desktop PC (Default)") {
                Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode", systemImage: "iphone") }
            }
            Section("Protection") {
                Toggle(isOn: $vm.isAdBlockerEnabled) { Label("Ad Blocker", systemImage: "shield.lefthalf.filled") }
                Toggle(isOn: $vm.isPopUpBlockerEnabled) { Label("100% Pop-Up Blocker", systemImage: "hand.raised.fill") }
                Button { showSettingsSheet = true } label: { Label("Browser Settings", systemImage: "gearshape") }
            }
            Section("Video") {
                Button { vm.activeTab.enterActiveVideoFullscreen() } label: { Label("Full-Screen Active Video", systemImage: "arrow.up.left.and.arrow.down.right") }
                Button { vm.showVideoResolutionPicker = true } label: { Label("Download Video on Page", systemImage: "arrow.down.circle.fill") }
                Button { vm.activeTab.refreshDetectedVideos() } label: { Label("Refresh Active Video (Skip Ad)", systemImage: "arrow.clockwise") }
                Button { showDownloadsSheet = true } label: { Label(downloadManager.activeCount > 0 ? "Downloads (\(downloadManager.activeCount) active)" : "Downloads", systemImage: "folder.fill") }
            }
            Divider()
            Button { vm.activeTab.goHome(); vm.startPageSection = .favorites } label: { Label("Start Page / Home", systemImage: "house") }
            if vm.activeTab.canGoForward { Button { vm.activeTab.webView.goForward() } label: { Label("Forward", systemImage: "chevron.right") } }
            Button { showAddFavoriteSheet = true } label: { Label("Add to Favorites", systemImage: "star") }
            Button { vm.addToReadingList(title: vm.activeTab.title, url: vm.activeTab.urlString) } label: { Label("Add to Reading List", systemImage: "eyeglasses") }
            Button { vm.activeTab.goHome(); vm.startPageSection = .history } label: { Label("History", systemImage: "clock") }
            Divider()
            Toggle(isOn: $vm.adaptiveDarkMode) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
            Button { showShareSheet = true } label: { Label("Share", systemImage: "square.and.arrow.up") }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: vm.isMobileMode ? "iphone" : "desktopcomputer").font(.system(size: 16, weight: .medium)).foregroundColor(Color.white.opacity(0.9)).frame(width: 28, height: 28)
                if downloadManager.activeCount > 0 { Circle().fill(Color.blue).frame(width: 7, height: 7).offset(x: 1, y: 2) }
                else if vm.isAdBlockerEnabled { Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: 1, y: 2) }
            }
        }
    }

    private func openURL(_ url: String) { isAddressBarFocused = false; vm.activeTab.loadInput(url) }
    private func submitAddressBar() {
        let q = addressText.trimmingCharacters(in: .whitespacesAndNewlines); isAddressBarFocused = false
        guard !q.isEmpty else { return }
        vm.activeTab.loadInput(q)
    }
}
