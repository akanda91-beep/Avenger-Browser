import SwiftUI
import WebKit
import Combine
import UIKit
import AVKit
import AVFoundation
import Network

// MARK: - Models

struct AvengerFavorite: Identifiable, Codable, Equatable {
    var id = UUID(), title: String, url: String, colorHex: String
}

struct AvengerHistoryEntry: Identifiable, Codable, Equatable {
    var id = UUID(), title: String, url: String, date: Date
}

struct AvengerReadingItem: Identifiable, Codable, Equatable {
    var id = UUID(), title: String, url: String, addedDate: Date
}

struct AvengerDetectedVideo: Identifiable, Hashable {
    let id = UUID()
    var title: String, url: String, qualityLabel: String, format: String, referer: String
    var sortScore: Int, estimatedBytes: Int64?
    var durationSeconds: Double = 0
    var isLikelyAd: Bool = false
    var isOriginal: Bool = false
    var isActiveMatch: Bool = false
    var targetCompressHeight: Int? = nil
    var sourceGroup: String = ""
    var detectedAt: Date = Date()
}

enum AvengerDownloadStatus: String, Codable {
    case downloading, paused, waitingForNetwork, merging, converting, completed, failed, cancelled
}

struct AvengerDownloadTaskItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String, qualityLabel: String, sourceURL: String, refererURL: String, format: String, localFileName: String
    var status: AvengerDownloadStatus
    var progress: Double, downloadedBytes: Int64, totalBytes: Int64, speedBytesPerSec: Double
    var statusNote: String?, errorMessage: String?
    var targetCompressHeight: Int?
    var createdAt: Date = Date()
}

struct AvengerExportURL: Identifiable { let id = UUID(), url: URL }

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

// MARK: - Helpers & Glass Style

private func avengerSnapRes(_ h: Int) -> Int {
    guard h >= 140 else { return 0 }
    if h >= 1900 { return 2160 }; if h >= 1300 { return 1440 }; if h >= 950 { return 1080 }
    if h >= 640 { return 720 }; if h >= 420 { return 480 }; if h >= 310 { return 360 }
    return 240
}

private func avengerFmtBytes(_ bytes: Int64) -> String {
    guard bytes > 0 else { return "0 KB" }
    let f = ByteCountFormatter(); f.allowedUnits = [.useKB, .useMB, .useGB]; f.countStyle = .file
    return f.string(fromByteCount: bytes)
}

private func avengerFmtSpeed(_ bps: Double) -> String { bps > 0 ? "\(avengerFmtBytes(Int64(bps)))/s" : "Connecting..." }

private func avengerFmtDur(_ s: Double) -> String {
    guard s.isFinite, s >= 1 else { return "" }
    let t = Int(s), h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

private extension Color {
    init(avengerHex hex: String) {
        let c = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0; Scanner(string: c).scanHexInt64(&v)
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
            .background(ZStack { Capsule().fill(.ultraThinMaterial); Capsule().fill(darkTint ? Color.black.opacity(0.34) : Color.white.opacity(0.08)) })
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.12), Color.white.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9))
            .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 5)
    }
}

private struct AvengerGlassCircle: ViewModifier {
    var darkTint = false
    func body(content: Content) -> some View {
        content
            .background(ZStack { Circle().fill(.ultraThinMaterial); Circle().fill(darkTint ? Color.black.opacity(0.32) : Color.white.opacity(0.08)) })
            .overlay(Circle().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.12), Color.white.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9))
            .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 4)
    }
}

private extension View {
    func avGlassCapsule(darkTint: Bool = false) -> some View { modifier(AvengerGlassCapsule(darkTint: darkTint)) }
    func avGlassCircle(darkTint: Bool = false) -> some View { modifier(AvengerGlassCircle(darkTint: darkTint)) }
}

final class AvengerKeyboardObserver: ObservableObject {
    @Published var isVisible = false
    private var cancellables = Set<AnyCancellable>()
    init() {
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self?.isVisible = true } }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self?.isVisible = false } }.store(in: &cancellables)
    }
}

// MARK: - Native Ad & Pop-Up Blocker Engine

private final class AvengerAdBlockerEngine {
    static let shared = AvengerAdBlockerEngine()
    private var compiledRuleList: WKContentRuleList?
    private var pending: [(WKContentRuleList?) -> Void] = []
    private var isCompiling = false

    static let blockedDomains: [String] = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "imasdk.googleapis.com", "pagead2.googlesyndication.com", "google-analytics.com", "googletagmanager.com",
        "adnxs.com", "adsrvr.org", "rubiconproject.com", "pubmatic.com", "openx.net", "criteo.com",
        "outbrain.com", "taboola.com", "mgid.com", "revcontent.com", "amazon-adsystem.com", "moatads.com",
        "spotxchange.com", "teads.tv", "springserve.com", "innovid.com", "smartadserver.com", "adform.net",
        "exoclick.com", "exosrv.com", "realsrv.com", "magsrv.com", "juicyads.com", "trafficjunky.net",
        "trafficjunky.com", "trafficfactory.biz", "trafficstars.com", "adsterra.com", "popads.net",
        "popcash.net", "propellerads.com", "onclickads.net", "hilltopads.net", "hilltopads.com",
        "adcash.com", "acscdn.com", "adspyglass.com", "clickadu.com", "plugrush.com", "monetag.com",
        "alwingulla.com", "tsyndicate.com", "betteradsystem.com", "zeroredirect.com", "highperformanceformat.com"
    ]

    static func isAdOrPopupURL(_ url: URL) -> Bool {
        let abs = url.absoluteString.lowercased(), host = (url.host ?? "").lowercased()
        if blockedDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        return ["/pagead/", "/ptracking", "ad_type=", "adunit", "popunder", "clickunder", "preroll", "vast.xml", "vmap"].contains { abs.contains($0) }
    }

    func prepareRuleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let list = compiledRuleList { completion(list); return }
        pending.append(completion); guard !isCompiling else { return }; isCompiling = true
        var rules: [[String: Any]] = Self.blockedDomains.map { d in
            let esc = d.replacingOccurrences(of: ".", with: "\\.")
            return ["trigger": ["url-filter": "^https?://([^/]+\\.)?\(esc)/.*", "load-type": ["third-party"]], "action": ["type": "block"]]
        }
        for f in [
            "^https?://.*youtube\\.com/api/stats/ads.*", "^https?://.*youtube\\.com/pagead/.*",
            "^https?://.*youtube\\.com/ptracking.*", "^https?://.*youtube\\.com/get_midroll_info.*",
            "^https?://.*\\.doubleclick\\.net/.*", "^https?://.*googlesyndication\\.com/.*",
            "^https?://.*(popunder|clickunder|adserver|vast\\.xml|vmap).*"
        ] { rules.append(["trigger": ["url-filter": f], "action": ["type": "block"]]) }
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": ".adsbygoogle, ins.adsbygoogle, iframe[src*='doubleclick'], iframe[src*='googlesyndication'], iframe[src*='exoclick'], iframe[src*='juicyads'], iframe[src*='adsterra'], iframe[src*='popads'], [id^='google_ads_'], .ytp-ad-module, .ytp-ad-overlay-container, ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, #player-ads, #masthead-ad, .ad-banner, .video-ads, .vast-blocker"]
        ])
        guard let data = try? JSONSerialization.data(withJSONObject: rules), let json = String(data: data, encoding: .utf8) else { finish(nil); return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "AvengerAdBlockRulesV5", encodedContentRuleList: json) { [weak self] list, _ in self?.finish(list) }
    }

    private func finish(_ list: WKContentRuleList?) {
        DispatchQueue.main.async { self.compiledRuleList = list; self.isCompiling = false; let c = self.pending; self.pending.removeAll(); c.forEach { $0(list) } }
    }
}

// MARK: - Injected Scripts

private enum AvengerScripts {
    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    static let desktopSpoofJS = #"""
    (function() {
        if (window.__avDesk) return; window.__avDesk = true;
        var ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
        function def(o, k, v) { try { Object.defineProperty(o, k, { get: function() { return v; }, configurable: true }); } catch (e) {} }
        def(Navigator.prototype, 'userAgent', ua);
        def(Navigator.prototype, 'appVersion', '5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36');
        def(Navigator.prototype, 'platform', 'Win32'); def(Navigator.prototype, 'vendor', 'Google Inc.');
        def(Navigator.prototype, 'maxTouchPoints', 0); def(Navigator.prototype, 'hardwareConcurrency', 8);
        def(Navigator.prototype, 'userAgentData', {
            brands: [{ brand: 'Google Chrome', version: '131' }, { brand: 'Chromium', version: '131' }],
            mobile: false, platform: 'Windows',
            getHighEntropyValues: function() { return Promise.resolve({ architecture: 'x86', bitness: '64', mobile: false, platform: 'Windows', platformVersion: '15.0.0' }); },
            toJSON: function() { return { mobile: false, platform: 'Windows' }; }
        });
        def(Screen.prototype, 'width', 1920); def(Screen.prototype, 'height', 1080);
        def(Screen.prototype, 'availWidth', 1920); def(Screen.prototype, 'availHeight', 1040);
        def(window, 'outerWidth', 1920); def(window, 'outerHeight', 1080); def(window, 'orientation', undefined);
        try {
            var omm = window.matchMedia.bind(window);
            window.matchMedia = function(q) {
                var s = String(q || '').toLowerCase().replace(/\s+/g, ''), f = null;
                if (s.indexOf('pointer:coarse') !== -1 || s.indexOf('hover:none') !== -1) f = false;
                else if (s.indexOf('pointer:fine') !== -1 || s.indexOf('hover:hover') !== -1) f = true;
                var m = omm(q);
                return f === null ? m : { matches: f, media: q, onchange: null, addListener: function(){}, removeListener: function(){}, addEventListener: function(){}, removeEventListener: function(){}, dispatchEvent: function(){ return false; } };
            };
        } catch (e) {}
        function vp() {
            try {
                var h = document.head || document.documentElement; if (!h) return;
                var m = document.querySelector('meta[name="viewport"]'), val = 'width=1280, initial-scale=0.31, minimum-scale=0.1, maximum-scale=5.0, user-scalable=yes';
                if (!m) { m = document.createElement('meta'); m.name = 'viewport'; m.content = val; h.appendChild(m); }
                else if (m.content !== val) m.setAttribute('content', val);
            } catch (e) {}
        }
        vp(); document.addEventListener('DOMContentLoaded', vp, { once: true });
    })();
    """#

    /// Fixes YouTube "Your browser does not support full screen" by polyfilling Fullscreen API & invoking native webkitEnterFullscreen synchronously
    static let fullscreenBridgeJS = #"""
    (function() {
        if (window.__avFS) return; window.__avFS = true;
        var origRFS = Element.prototype.requestFullscreen;
        var origWRFS = Element.prototype.webkitRequestFullscreen;

        try { Object.defineProperty(Document.prototype, 'fullscreenEnabled', { get: function() { return true; }, configurable: true }); } catch (e) {}
        try { Object.defineProperty(Document.prototype, 'webkitFullscreenEnabled', { get: function() { return true; }, configurable: true }); } catch (e) {}

        function bestVid(root) {
            var scope = (root && root.querySelectorAll) ? root : document;
            var vids = Array.from(scope.querySelectorAll('video'));
            if (!vids.length && scope !== document) vids = Array.from(document.querySelectorAll('video'));
            var best = null, ms = -1;
            vids.forEach(function(v) {
                var r = v.getBoundingClientRect(), area = r.width * r.height;
                var isAd = Boolean(v.closest && v.closest('.ad-showing, .ad-interrupting, .video-ads'));
                var sc = area + (!v.paused ? 2000000 : 0) - (isAd ? 5000000 : 0);
                if (area > 4000 && sc > ms) { ms = sc; best = v; }
            });
            return best || vids[0] || null;
        }

        function enterNativeFS(el) {
            var v = (el && el.tagName === 'VIDEO') ? el : bestVid(el);
            if (v && typeof v.webkitEnterFullscreen === 'function') {
                try { v.webkitEnterFullscreen(); return Promise.resolve(); } catch (e) {}
            }
            if (origRFS && el) { try { var p = origRFS.call(el); return (p && p.then) ? p : Promise.resolve(); } catch (e) {} }
            if (origWRFS && el) { try { origWRFS.call(el); return Promise.resolve(); } catch (e) {} }
            return Promise.resolve();
        }

        try { Element.prototype.requestFullscreen = function() { return enterNativeFS(this); }; } catch (e) {}
        try { Element.prototype.webkitRequestFullscreen = function() { return enterNativeFS(this); }; } catch (e) {}
        window.__avengerEnterVideoFullscreen = function() { enterNativeFS(document); };

        document.addEventListener('click', function(e) {
            try {
                var t = e.target; if (!t || !t.closest) return;
                var fsBtn = t.closest('.ytp-fullscreen-button, .vjs-fullscreen-control, .jw-icon-fullscreen, .plyr__control[data-plyr="fullscreen"], button[aria-label*="full screen" i], button[title*="full screen" i], button[aria-label*="fullscreen" i]');
                if (!fsBtn) return;
                var v = bestVid(document);
                if (v && typeof v.webkitEnterFullscreen === 'function') {
                    e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
                    try { v.webkitEnterFullscreen(); } catch (err) { enterNativeFS(v); }
                }
            } catch (err) {}
        }, true);

        function fixAttrs() {
            document.querySelectorAll('video').forEach(function(v) { v.setAttribute('playsinline', ''); v.setAttribute('webkit-playsinline', ''); });
            document.querySelectorAll('iframe').forEach(function(f) {
                f.setAttribute('allowfullscreen', 'true'); f.setAttribute('webkitallowfullscreen', 'true');
                var a = f.getAttribute('allow') || '';
                if (a.indexOf('fullscreen') === -1) f.setAttribute('allow', a ? (a + '; fullscreen') : 'fullscreen; autoplay; picture-in-picture');
            });
        }
        setInterval(fixAttrs, 1500); fixAttrs();
    })();
    """#

    static let popUpBlockerJS = #"""
    (function() {
        if (window.__avPop) return; window.__avPop = true;
        function notify(d) { try { window.webkit.messageHandlers.avengerVideo.postMessage({ type: 'blockedPopup', detail: String(d || 'Pop-up') }); } catch (e) {} }
        try { window.open = function(u) { notify(u); return { closed: true, focus: function(){}, blur: function(){}, close: function(){}, location: { href: '' } }; }; } catch (e) {}
        document.addEventListener('click', function(e) {
            try {
                var el = e.target; while (el && el.tagName !== 'A') el = el.parentElement;
                if (!el) return;
                var tgt = (el.getAttribute('target') || '').toLowerCase(), href = (el.getAttribute('href') || '').toLowerCase(), cross = false;
                try { cross = new URL(el.href, location.href).hostname !== location.hostname; } catch (err) {}
                var cs = getComputedStyle(el), r = el.getBoundingClientRect();
                if ((cs.position === 'fixed' || cs.position === 'absolute') && r.width >= innerWidth * 0.7 && r.height >= innerHeight * 0.5 && (parseFloat(cs.opacity) < 0.15 || cs.backgroundColor === 'rgba(0, 0, 0, 0)') && cross) {
                    e.preventDefault(); e.stopImmediatePropagation(); el.remove(); notify(el.href); return;
                }
                if (tgt === '_blank' || tgt === '_new') {
                    e.preventDefault(); e.stopImmediatePropagation();
                    if (!cross && href && !href.startsWith('javascript:')) location.href = el.href; else notify(el.href);
                }
            } catch (err) {}
        }, true);
        setInterval(function() {
            try {
                document.querySelectorAll('a[target="_blank"], div[style*="z-index"], iframe[style*="opacity: 0"]').forEach(function(n) {
                    if ((n.id && n.id.indexOf('__avenger') === 0) || (n.querySelector && n.querySelector('video'))) return;
                    var cs = getComputedStyle(n), r = n.getBoundingClientRect();
                    if ((parseInt(cs.zIndex, 10) || 0) >= 9999 && (cs.position === 'fixed' || cs.position === 'absolute') && r.width >= innerWidth * 0.65 && r.height >= innerHeight * 0.4 && (parseFloat(cs.opacity) <= 0.05 || cs.backgroundColor === 'rgba(0, 0, 0, 0)')) {
                        n.remove(); notify('Overlay trap');
                    }
                });
            } catch (e) {}
        }, 1500);
    })();
    """#

    static let adBlockerJS = #"""
    (function() {
        if (window.__avAd) return; window.__avAd = true;
        function notify() { try { window.webkit.messageHandlers.avengerVideo.postMessage({ type: 'blockedAd' }); } catch (e) {} }
        var css = document.createElement('style');
        css.textContent = '.adsbygoogle, ins.adsbygoogle, [id^="google_ads_"], .ytp-ad-module, .ytp-ad-overlay-container, ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, #player-ads, #masthead-ad, .ad-banner, .video-ads, .vast-blocker, iframe[src*="doubleclick"], iframe[src*="exoclick"], iframe[src*="juicyads"], iframe[src*="adsterra"], iframe[src*="popads"] { display:none!important; visibility:hidden!important; height:0!important; }';
        (document.head || document.documentElement).appendChild(css);
        function skip() {
            try {
                ['.ytp-ad-skip-button', '.ytp-ad-skip-button-modern', '.ytp-skip-ad-button', 'button[class*="skip-ad"]', '.videoAdUiSkipButton'].forEach(function(sel) {
                    document.querySelectorAll(sel).forEach(function(b) { if (b && b.offsetParent !== null) { b.click(); notify(); } });
                });
                var ytp = document.querySelector('.html5-video-player.ad-showing, .html5-video-player.ad-interrupting');
                if (ytp) {
                    var v = ytp.querySelector('video');
                    if (v) { v.muted = true; if (isFinite(v.duration) && v.duration > 0) v.currentTime = v.duration; else v.playbackRate = 16; notify(); }
                }
                var m = document.querySelector('ytd-enforcement-message-view-model');
                if (m) { var d = m.closest('tp-yt-paper-dialog'); if (d) d.remove(); var mv = document.querySelector('video'); if (mv && mv.paused) mv.play().catch(function(){}); }
            } catch (e) {}
        }
        setInterval(skip, 500);
    })();
    """#

    /// Better ad-clip flagging, #EXTM3U body peeking, and resource byte-size forwarding
    static let videoSnifferJS = #"""
    (function() {
        if (window.__avSniff) return; window.__avSniff = true;
        var seen = new Set();
        window.__avClearSeen = function() { seen.clear(); };
        var ads = [
            'doubleclick', 'googlesyndication', 'googleadservices', 'imasdk', 'exoclick', 'exosrv', 'realsrv', 'magsrv',
            'juicyads', 'trafficjunky', 'trafficfactory', 'trafficstars', 'popads', 'popcash', 'propellerads', 'adsterra',
            'hilltopads', 'adcash', 'acscdn', 'clickadu', 'plugrush', 'monetag', 'tsyndicate', 'spotx', 'springserve',
            'innovid', 'teads', 'vast', 'vpaid', 'vmap', 'preroll', 'pre-roll', 'midroll', 'outstream', 'adserver',
            'adtag', 'adunit', 'pagead', '/ads/', '_ad.', '-ad.', 'sponsor', 'ctier='
        ];
        function isAd(u, d, forced) {
            if (forced) return true;
            var l = String(u || '').toLowerCase();
            for (var i = 0; i < ads.length; i++) if (l.indexOf(ads[i]) !== -1) return true;
            return (d && d > 0 && d < 25);
        }
        function post(p) { try { window.webkit.messageHandlers.avengerVideo.postMessage(p); } catch (e) {} }
        function abs(u) { try { return new URL(u, location.href).href; } catch (e) { return u; } }
        function qGuess(l) {
            if (l.indexOf('2160') !== -1 || l.indexOf('4k') !== -1) return '2160p';
            if (l.indexOf('1440') !== -1) return '1440p';
            if (l.indexOf('1080') !== -1) return '1080p';
            if (l.indexOf('720') !== -1) return '720p';
            if (l.indexOf('480') !== -1) return '480p';
            if (l.indexOf('360') !== -1) return '360p';
            if (l.indexOf('240') !== -1) return '240p';
            return 'Direct Video';
        }
        function report(url, q, fmt, title, size, dur, forcedAd) {
            if (!url || url.indexOf('blob:') === 0 || url.indexOf('data:') === 0) return;
            var d = (typeof dur === 'number' && isFinite(dur) && dur > 0) ? dur : 0;
            var sz = (typeof size === 'number' && isFinite(size) && size > 0) ? size : 0;
            var flagged = isAd(url, d, forcedAd);
            if (seen.has(url) && d === 0 && sz === 0) return;
            seen.add(url);
            post({ type: 'stream', url: url, quality: q || 'Direct Video', format: fmt || 'MP4', title: title || document.title || 'Video', referer: location.href, size: sz, duration: d, isAd: flagged });
        }
        function classify(raw) {
            if (!raw || typeof raw !== 'string' || raw.indexOf('blob:') === 0 || raw.indexOf('data:') === 0) return null;
            var a = abs(raw), l = a.toLowerCase();
            if (l.indexOf('.m3u8') !== -1 || l.indexOf('format=m3u8') !== -1) return { url: a, format: 'HLS', quality: 'Auto (HLS)' };
            if (l.indexOf('.mp4') !== -1 || l.indexOf('mime=video%2fmp4') !== -1 || l.indexOf('mime=video/mp4') !== -1) return { url: a, format: 'MP4', quality: qGuess(l) };
            if (l.indexOf('.webm') !== -1 || l.indexOf('mime=video%2fwebm') !== -1) return { url: a, format: 'WEBM', quality: qGuess(l) };
            if (l.indexOf('.mov') !== -1 || l.indexOf('.m4v') !== -1) return { url: a, format: 'MP4', quality: qGuess(l) };
            return null;
        }
        function ytInspect(data) {
            try {
                if (!data || !data.streamingData) return;
                var t = (data.videoDetails && data.videoDetails.title) || document.title || 'Video';
                var d = (data.videoDetails && data.videoDetails.lengthSeconds) ? parseFloat(data.videoDetails.lengthSeconds) : 0;
                if (data.streamingData.hlsManifestUrl) report(data.streamingData.hlsManifestUrl, 'Auto (HLS)', 'HLS', t, 0, d, false);
                (data.streamingData.formats || []).forEach(function(f) { if (f && f.url) report(f.url, f.qualityLabel || (f.height ? f.height + 'p' : 'MP4'), 'MP4', t, parseInt(f.contentLength || '0', 10), d, false); });
                (data.streamingData.adaptiveFormats || []).forEach(function(f) { if (f && f.url && f.mimeType && f.mimeType.indexOf('video/mp4') !== -1) report(f.url, f.qualityLabel || (f.height ? f.height + 'p' : 'HD'), 'MP4', t, parseInt(f.contentLength || '0', 10), d, false); });
            } catch (e) {}
        }
        window.__avReport = report; window.__avClassify = classify; window.__avPost = post; window.__avYT = ytInspect;

        var of = window.fetch;
        if (of) window.fetch = function() {
            var a = arguments;
            try { var u = typeof a[0] === 'string' ? a[0] : (a[0] && a[0].url) || ''; var m = classify(u); if (m) report(m.url, m.quality, m.format, document.title, 0, 0, false); } catch (e) {}
            return of.apply(this, a).then(function(r) {
                try {
                    var ru = r.url || '', lru = ru.toLowerCase(), ct = (r.headers && r.headers.get('content-type') || '').toLowerCase();
                    var cl = parseInt((r.headers && r.headers.get('content-length')) || '0', 10) || 0;
                    if (ct.indexOf('mpegurl') !== -1 || lru.indexOf('.m3u8') !== -1) report(ru, 'Auto (HLS)', 'HLS', document.title, cl, 0, false);
                    else if (ct.indexOf('video/') !== -1) report(ru, qGuess(lru), ct.indexOf('webm') !== -1 ? 'WEBM' : 'MP4', document.title, cl, 0, false);
                    else if (lru.indexOf('/youtubei/v1/player') !== -1) r.clone().json().then(ytInspect).catch(function(){});
                    else if (cl < 200000 && /(playlist|master|manifest|hls|index)/.test(lru)) {
                        r.clone().text().then(function(t) { if (t && t.indexOf('#EXTM3U') === 0) report(ru, 'Auto (HLS)', 'HLS', document.title, 0, 0, false); }).catch(function(){});
                    }
                } catch (e) {}
                return r;
            });
        };
        var oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(m, u) { this.__u = u; try { var c = classify(u); if (c) report(c.url, c.quality, c.format, document.title, 0, 0, false); } catch (e) {} return oo.apply(this, arguments); };
        XMLHttpRequest.prototype.send = function() {
            this.addEventListener('load', function() {
                try {
                    var u = this.responseURL || this.__u || '', lu = u.toLowerCase(), ct = (this.getResponseHeader('content-type') || '').toLowerCase();
                    var cl = parseInt(this.getResponseHeader('content-length') || '0', 10) || 0;
                    if (ct.indexOf('mpegurl') !== -1) report(u, 'Auto (HLS)', 'HLS', document.title, cl, 0, false);
                    else if (ct.indexOf('video/') !== -1) report(u, qGuess(lu), 'MP4', document.title, cl, 0, false);
                    else if (lu.indexOf('/youtubei/v1/player') !== -1 && this.responseText) ytInspect(JSON.parse(this.responseText));
                    else if (typeof this.responseText === 'string' && this.responseText.indexOf('#EXTM3U') === 0) report(u, 'Auto (HLS)', 'HLS', document.title, 0, 0, false);
                } catch (e) {}
            });
            return os.apply(this, arguments);
        };
    })();
    """#

    /// Playable-video-only floating controls + iframe refresh broadcast + active src/duration reporting
    static let videoOverlayJS = #"""
    (function() {
        if (window.__avOverlay) return; window.__avOverlay = true;
        var wrapId = '__avenger_floating_dl_wrap', activeVideo = null;

        function isInsideAd(v) {
            try { return Boolean(v.closest && v.closest('.ad-showing, .ad-interrupting, .video-ads, [class*="preroll"], [id*="preroll"], [class*="vast-"]')); }
            catch (e) { return false; }
        }

        function isPlayable(v) {
            try {
                var cs = getComputedStyle(v);
                if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) < 0.1) return false;
                var r = v.getBoundingClientRect();
                if (r.width < 180 || r.height < 100 || r.bottom <= 40 || r.top >= innerHeight - 40) return false;
                var dur = (v.duration && isFinite(v.duration)) ? v.duration : 0;
                if (v.muted && v.loop && !v.controls && (dur === 0 || dur < 18)) return false;
                var hasFrame = (v.videoWidth >= 160 && v.videoHeight >= 90);
                var hasPlay = (v.readyState >= 2 || v.currentTime > 0 || !v.paused);
                var hasSrc = Boolean(v.currentSrc || v.src || v.querySelector('source[src]'));
                return hasFrame || (hasPlay && hasSrc);
            } catch (e) { return false; }
        }

        function scan() {
            try { if (window.ytInitialPlayerResponse && window.__avYT) window.__avYT(window.ytInitialPlayerResponse); } catch (e) {}
            try {
                if (performance && performance.getEntriesByType) {
                    performance.getEntriesByType('resource').slice(-60).forEach(function(e) {
                        var m = e && e.name && window.__avClassify ? window.__avClassify(e.name) : null;
                        if (m && window.__avReport) {
                            var sz = e.decodedBodySize || e.encodedBodySize || e.transferSize || 0;
                            window.__avReport(m.url, m.quality, m.format, document.title, sz, 0, false);
                        }
                    });
                }
            } catch (e) {}

            var best = null, maxScore = -1;
            Array.from(document.querySelectorAll('video')).forEach(function(v) {
                try {
                    var dur = (v.duration && isFinite(v.duration)) ? v.duration : 0, adBox = isInsideAd(v), srcs = [];
                    if (v.currentSrc) srcs.push({ s: v.currentSrc, l: v.videoHeight ? v.videoHeight + 'p' : '' });
                    if (v.src) srcs.push({ s: v.src, l: v.videoHeight ? v.videoHeight + 'p' : '' });
                    v.querySelectorAll('source').forEach(function(x) { if (x.src) srcs.push({ s: x.src, l: x.getAttribute('label') || x.getAttribute('size') || '' }); });
                    srcs.forEach(function(it) {
                        if (it.s && it.s.indexOf('blob:') !== 0 && window.__avReport) {
                            var c = window.__avClassify ? window.__avClassify(it.s) : null;
                            window.__avReport(it.s, it.l || (c ? c.quality : 'Direct Video'), c ? c.format : (it.s.toLowerCase().indexOf('.m3u8') !== -1 ? 'HLS' : 'MP4'), document.title, 0, dur, adBox);
                        }
                    });
                    if (isPlayable(v)) {
                        var r = v.getBoundingClientRect();
                        var sc = (r.width * r.height) + (!v.paused ? 2000000 : 0) + (dur >= 30 ? 3000000 : 0) - (adBox ? 6000000 : 0);
                        if (sc > maxScore) { maxScore = sc; best = v; }
                    }
                } catch (e) {}
            });
            activeVideo = best;
            if (window.top === window) renderBar(best);
        }

        window.__avengerResetAndRescan = function() {
            if (window.__avClearSeen) window.__avClearSeen();
            scan();
            document.querySelectorAll('iframe').forEach(function(f) { try { f.contentWindow.postMessage({ __avRescan: true }, '*'); } catch (e) {} });
        };
        window.addEventListener('message', function(e) { if (e && e.data && e.data.__avRescan) window.__avengerResetAndRescan(); });

        function mkBtn(html, title, circle) {
            var b = document.createElement('button'); b.type = 'button'; b.title = title; b.innerHTML = html;
            b.style.cssText = 'display:inline-flex;align-items:center;justify-content:center;' + (circle ? 'width:32px;height:32px;font-size:14px;' : 'padding:6px 13px;font-size:13px;') + 'border-radius:999px;border:1px solid rgba(255,255,255,0.45);background:rgba(15,23,42,0.84);backdrop-filter:blur(10px);-webkit-backdrop-filter:blur(10px);color:#fff;font-family:-apple-system,sans-serif;font-weight:700;box-shadow:0 4px 16px rgba(0,0,0,0.45);cursor:pointer;';
            return b;
        }

        function ensureBar() {
            var w = document.getElementById(wrapId); if (w) return w;
            w = document.createElement('div'); w.id = wrapId;
            w.style.cssText = 'position:fixed;z-index:2147483647;display:none;align-items:center;gap:6px;user-select:none;';

            var dl = mkBtn('<span style="font-size:14px;margin-right:4px;">&#8595;</span>Download', 'Download Video', false);
            dl.addEventListener('click', function(e) {
                e.preventDefault(); e.stopPropagation(); scan();
                var vh = (activeVideo && activeVideo.videoHeight) ? activeVideo.videoHeight : 0;
                var src = (activeVideo && (activeVideo.currentSrc || activeVideo.src)) || '';
                var dur = (activeVideo && isFinite(activeVideo.duration)) ? activeVideo.duration : 0;
                if (window.__avPost) window.__avPost({ type: 'openPicker', title: document.title || 'Video', videoHeight: vh, activeSrc: src, activeDuration: dur });
            }, true);

            var rf = mkBtn('&#8635;', 'Refresh active video (skip ad)', true);
            rf.addEventListener('click', function(e) {
                e.preventDefault(); e.stopPropagation(); rf.innerHTML = '&#10003;';
                if (window.__avPost) window.__avPost({ type: 'clearStreams' });
                setTimeout(function() { window.__avengerResetAndRescan(); setTimeout(function() { rf.innerHTML = '&#8635;'; }, 650); }, 120);
            }, true);

            var fs = mkBtn('&#9974;', 'Full-Screen Video', true);
            fs.addEventListener('click', function(e) {
                e.preventDefault(); e.stopPropagation();
                if (window.__avengerEnterVideoFullscreen) window.__avengerEnterVideoFullscreen();
            }, true);

            w.appendChild(dl); w.appendChild(rf); w.appendChild(fs);
            (document.body || document.documentElement).appendChild(w);
            return w;
        }

        function renderBar(v) {
            var w = ensureBar();
            if (!v || document.fullscreenElement || document.webkitFullscreenElement) { w.style.display = 'none'; return; }
            var r = v.getBoundingClientRect();
            w.style.top = (r.top < 46 ? Math.max(8, r.top + 10) : Math.max(8, r.top - 38)) + 'px';
            w.style.right = Math.max(10, innerWidth - r.right + 10) + 'px';
            w.style.display = 'inline-flex';
        }

        setInterval(scan, 1000);
        addEventListener('scroll', scan, { passive: true });
        document.addEventListener('play', scan, true);
        document.addEventListener('canplay', scan, true);
        scan();
    })();
    """#

    static let darkModeOnJS = #"""
    (function() {
        if (document.getElementById('avenger-dark')) return;
        var bg = getComputedStyle(document.body || document.documentElement).backgroundColor;
        if (bg && bg !== 'rgba(0, 0, 0, 0)' && bg !== 'transparent') {
            var m = bg.match(/\d+/g);
            if (m && m.length >= 3 && (0.299 * +m[0] + 0.587 * +m[1] + 0.114 * +m[2]) < 120) return;
        }
        var s = document.createElement('style'); s.id = 'avenger-dark';
        s.textContent = 'html { filter: invert(0.92) hue-rotate(180deg) !important; background: #121212 !important; } img, video, picture, canvas, iframe, [style*="background-image"] { filter: invert(1) hue-rotate(180deg) !important; }';
        (document.head || document.documentElement).appendChild(s);
    })();
    """#
    static let darkModeOffJS = "var el = document.getElementById('avenger-dark'); if (el) el.remove();"
}

// MARK: - Media Validation & Local TS Playback Server

private enum AvengerContainer { case mp4, mpegTS, webm, invalidHTML, unknown }

private enum AvengerMediaValidator {
    static func inspect(_ data: Data) -> AvengerContainer {
        guard data.count >= 12 else { return .unknown }
        let b = [UInt8](data.prefix(512))
        if let s = String(bytes: b.prefix(128), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           s.hasPrefix("<!doctype") || s.hasPrefix("<html") || s.hasPrefix("<?xml") || s.hasPrefix("{") || s.contains("<title>") { return .invalidHTML }
        if b.count >= 8, let box = String(bytes: b[4..<8], encoding: .ascii), ["ftyp", "moov", "mdat", "styp", "free", "wide"].contains(box) { return .mp4 }
        if b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3 { return .webm }
        return tsOffset(b) != nil ? .mpegTS : .unknown
    }
    static func inspectFile(_ url: URL) -> AvengerContainer {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? fh.close() }
        return inspect((try? fh.read(upToCount: 1024)) ?? Data())
    }
    static func tsOffset(_ b: [UInt8]) -> Int? {
        if b.count >= 377 { for i in 0...min(256, b.count - 377) where b[i] == 0x47 && b[i + 188] == 0x47 && b[i + 376] == 0x47 { return i } }
        else if b.count >= 189 { for i in 0...min(64, b.count - 189) where b[i] == 0x47 && b[i + 188] == 0x47 { return i } }
        else if b.first == 0x47 { return 0 }
        return nil
    }
    static func cleanSegment(_ data: Data) -> Data {
        guard data.count >= 377 else { return data }
        let h = [UInt8](data.prefix(640))
        if h.count >= 8, let box = String(bytes: h[4..<8], encoding: .ascii), ["ftyp", "styp", "moof", "sidx"].contains(box) { return data }
        if let off = tsOffset(h), off > 0 { return data.subdata(in: off..<data.count) }
        return data
    }
    static func isBadMime(_ mime: String?) -> Bool {
        guard let l = mime?.lowercased(), !l.isEmpty else { return false }
        return l.contains("text/html") || l.contains("xhtml") || l.contains("json") || l.contains("javascript") || l.contains("text/css")
    }
}

private final class AvengerLocalTSServer {
    private let queue = DispatchQueue(label: "avenger.local.ts")
    private var listener: NWListener?, fileURL: URL?, fileSize: Int64 = 0

    func start(for url: URL) -> URL? {
        stop(); fileURL = url
        fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        guard fileSize > 0, let l = try? NWListener(using: .tcp, on: .any) else { return nil }
        listener = l
        let sem = DispatchSemaphore(value: 0); var port: UInt16?
        l.stateUpdateHandler = { st in
            if case .ready = st { port = l.port?.rawValue; sem.signal() }
            else if case .failed = st { sem.signal() }
            else if case .cancelled = st { sem.signal() }
        }
        l.newConnectionHandler = { [weak self] in self?.handle($0) }
        l.start(queue: queue); _ = sem.wait(timeout: .now() + 1.5)
        guard let p = port else { stop(); return nil }
        return URL(string: "http://127.0.0.1:\(p)/playlist.m3u8")
    }
    func stop() { listener?.cancel(); listener = nil }
    deinit { stop() }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] d, _, _, e in
            guard let self = self, e == nil, let d = d, let txt = String(data: d, encoding: .utf8) else { conn.cancel(); return }
            let lines = txt.components(separatedBy: "\r\n"), parts = (lines.first ?? "").split(separator: " ")
            let path = parts.count >= 2 ? String(parts[1]) : "/"
            if path.contains("playlist.m3u8") {
                let body = Data("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:14400\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:14400.0,\nstream.ts\n#EXT-X-ENDLIST\n".utf8)
                var resp = Data("HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
                resp.append(body); conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
            } else if path.contains("stream.ts") {
                self.sendTS(conn, range: lines.first(where: { $0.lowercased().hasPrefix("range:") }))
            } else {
                conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    private func sendTS(_ conn: NWConnection, range: String?) {
        guard let u = fileURL, let fh = try? FileHandle(forReadingFrom: u) else { conn.cancel(); return }
        var s: Int64 = 0, e: Int64 = max(0, fileSize - 1), partial = false
        if let r = range, let eq = r.firstIndex(of: "=") {
            let b = r[r.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-", omittingEmptySubsequences: false)
            if b.count == 2 {
                if let sv = Int64(b[0]) { s = min(sv, max(0, fileSize - 1)); partial = true }
                if let ev = Int64(b[1]) { e = min(ev, max(0, fileSize - 1)) }
            }
        }
        let len = max(0, e - s + 1)
        let hdr = partial
            ? "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(s)-\(e)/\(fileSize)\r\nContent-Length: \(len)\r\nConnection: close\r\n\r\n"
            : "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Length: \(len)\r\nConnection: close\r\n\r\n"
        do { try fh.seek(toOffset: UInt64(s)) } catch { try? fh.close(); conn.cancel(); return }
        conn.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] err in
            if err != nil { try? fh.close(); conn.cancel() } else { self?.pump(fh, rem: len, on: conn) }
        })
    }

    private func pump(_ fh: FileHandle, rem: Int64, on conn: NWConnection) {
        if rem <= 0 { try? fh.close(); conn.cancel(); return }
        guard let c = try? fh.read(upToCount: Int(min(rem, 262_144))), !c.isEmpty else { try? fh.close(); conn.cancel(); return }
        let next = rem - Int64(c.count)
        conn.send(content: c, completion: .contentProcessed { [weak self] err in
            if err != nil || next <= 0 { try? fh.close(); conn.cancel() } else { self?.pump(fh, rem: next, on: conn) }
        })
    }
}

// MARK: - Resumable Anti-Block Downloader & Compression

private enum AvengerDLError: LocalizedError {
    case http(Int), badMedia(String), encrypted, noSegments
    var errorDescription: String? {
        switch self {
        case .http(410): return "HTTP 410 (Link expired or blocked). Tap Refresh Link."
        case .http(403): return "HTTP 403 (Blocked). Tap Refresh Link or Resume."
        case .http(let c): return "Server returned HTTP \(c)"
        case .badMedia(let m): return m
        case .encrypted: return "DRM/AES encrypted stream cannot be downloaded."
        case .noSegments: return "No downloadable video segments found."
        }
    }
    var isBlock: Bool {
        switch self {
        case .http(let c): return [401, 403, 410, 429, 503].contains(c)
        case .badMedia: return true
        default: return false
        }
    }
}

private func avengerIsNetErr(_ e: Error) -> Bool {
    let ns = e as NSError
    guard ns.domain == NSURLErrorDomain else { return false }
    return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed, NSURLErrorSecureConnectionFailed].contains(ns.code)
}

private struct AvengerBypass {
    enum Ref { case full, root, none }
    let name: String, ua: String, ref: Ref, origin: Bool, secFetch: Bool, cookies: Bool
    static func all(ua: String) -> [AvengerBypass] {
        [
            .init(name: "Browser Direct", ua: ua, ref: .full, origin: true, secFetch: true, cookies: true),
            .init(name: "Origin Bypass", ua: ua, ref: .root, origin: false, secFetch: false, cookies: true),
            .init(name: "Mobile UA Bypass", ua: AvengerScripts.mobileUA, ref: .root, origin: false, secFetch: false, cookies: true),
            .init(name: "Clean Direct", ua: AvengerScripts.desktopUA, ref: .none, origin: false, secFetch: false, cookies: false)
        ]
    }
}

private final class AvengerStreamWriter: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var fileURL: URL?, fh: FileHandle?, session: URLSession?, cont: CheckedContinuation<Void, Error>?
    private var offset: Int64 = 0, written: Int64 = 0, expected: Int64 = 0, lastBytes: Int64 = 0
    private var lastTime = Date(), checked = false, done = false, customErr: Error?
    private var onProg: ((Int64, Int64, Double) -> Void)?

    func stream(req base: URLRequest, to url: URL, onProg: @escaping (Int64, Int64, Double) -> Void) async throws {
        self.fileURL = url; self.onProg = onProg; self.done = false; self.customErr = nil
        let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        offset = sz; written = sz; lastBytes = sz; checked = sz > 0; lastTime = Date()
        var req = base; if sz > 0 { req.setValue("bytes=\(sz)-", forHTTPHeaderField: "Range") }
        let cfg = URLSessionConfiguration.ephemeral; cfg.timeoutIntervalForRequest = 25; cfg.timeoutIntervalForResource = 3600; cfg.waitsForConnectivity = false
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil); session = s
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                self.lock.lock(); self.cont = c; self.lock.unlock()
                s.dataTask(with: req).resume()
            }
        } onCancel: { s.invalidateAndCancel() }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive resp: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let h = resp as? HTTPURLResponse else { completionHandler(.allow); return }
        if AvengerMediaValidator.isBadMime(h.value(forHTTPHeaderField: "Content-Type") ?? resp.mimeType) {
            lock.lock(); customErr = AvengerDLError.badMedia("Server sent HTML instead of video."); lock.unlock(); completionHandler(.cancel); return
        }
        if h.statusCode == 416 { lock.lock(); let ok = offset > 0; lock.unlock(); if ok { completionHandler(.cancel); finish(nil); return } }
        guard (200...299).contains(h.statusCode) else {
            lock.lock(); customErr = AvengerDLError.http(h.statusCode); lock.unlock(); completionHandler(.cancel); return
        }
        lock.lock(); defer { lock.unlock() }
        guard let u = fileURL else { completionHandler(.cancel); return }
        do {
            if h.statusCode == 206 && offset > 0 {
                if let r = h.value(forHTTPHeaderField: "Content-Range"), let t = r.split(separator: "/").last, let v = Int64(t) { expected = v }
                else if h.expectedContentLength > 0 { expected = offset + h.expectedContentLength }
                if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
                let handle = try FileHandle(forWritingTo: u); try handle.seekToEnd(); fh = handle
            } else {
                FileManager.default.createFile(atPath: u.path, contents: nil)
                fh = try FileHandle(forWritingTo: u); offset = 0; written = 0; lastBytes = 0; checked = false; expected = max(0, h.expectedContentLength)
            }
            completionHandler(.allow)
        } catch { completionHandler(.cancel) }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if !checked {
            checked = true
            if AvengerMediaValidator.inspect(data) == .invalidHTML { customErr = AvengerDLError.badMedia("Server returned HTML page."); lock.unlock(); dataTask.cancel(); return }
        }
        do { try fh?.write(contentsOf: data) } catch { lock.unlock(); dataTask.cancel(); finish(error); return }
        written += Int64(data.count)
        let now = Date(), dt = now.timeIntervalSince(lastTime)
        var emit = false, spd = 0.0
        if dt >= 0.25 { spd = Double(max(0, written - lastBytes)) / dt; lastTime = now; lastBytes = written; emit = true }
        let w = written, e = expected, cb = onProg
        lock.unlock()
        if emit { cb?(w, e, spd) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
        lock.lock(); let c = customErr; lock.unlock(); finish(c ?? err)
    }

    private func finish(_ err: Error?) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true; try? fh?.close(); fh = nil
        let c = cont; cont = nil; let s = session; session = nil
        lock.unlock()
        s?.finishTasksAndInvalidate()
        if let e = err { c?.resume(throwing: e) } else { c?.resume(returning: ()) }
    }
}

final class AvengerDownloadManager: ObservableObject {
    @Published var items: [AvengerDownloadTaskItem] = [] { didSet { save() } }
    @Published var promptSaveItem: AvengerDownloadTaskItem?
    @Published var isNetworkOnline = true

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let key = "avenger_downloads_v3"
    private let monitor = NWPathMonitor()
    private let mQueue = DispatchQueue(label: "avenger.dl.net")
    private var primaryUA = AvengerScripts.desktopUA

    var downloadsDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("AvengerDownloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }
    var partialsDir: URL {
        let d = downloadsDir.appendingPathComponent("Partials", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }
    var activeCount: Int { items.filter { [.downloading, .merging, .converting, .waitingForNetwork].contains($0.status) }.count }

    init() {
        load()
        monitor.pathUpdateHandler = { [weak self] path in
            let on = (path.status == .satisfied)
            DispatchQueue.main.async {
                guard let self = self else { return }
                let wasOff = !self.isNetworkOnline; self.isNetworkOnline = on
                if on && (wasOff || self.items.contains(where: { $0.status == .waitingForNetwork })) {
                    self.items.filter { $0.status == .waitingForNetwork }.forEach { self.resume($0.id) }
                }
            }
        }
        monitor.start(queue: mQueue)
    }
    deinit { monitor.cancel() }

    func fileURL(for item: AvengerDownloadTaskItem) -> URL { downloadsDir.appendingPathComponent(item.localFileName) }
    private func partURL(_ id: UUID) -> URL { partialsDir.appendingPathComponent("\(id.uuidString).part") }
    private func hlsDir(_ id: UUID) -> URL {
        let d = partialsDir.appendingPathComponent("HLS_\(id.uuidString)", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }

    private func calcHLSDuration(_ text: String) -> Double {
        var total = 0.0
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("#EXTINF:") {
            let body = line.dropFirst(8)
            if let comma = body.firstIndex(of: ","), let val = Double(body[..<comma].trimmingCharacters(in: .whitespaces)) { total += val }
        }
        return total
    }

    /// Separates real playable video (and its resolutions) from short ad clips
    func resolveOptions(from detected: [AvengerDetectedVideo], activeSrc: String, activeDuration: Double, activeHeight: Int, webView: WKWebView) async -> (main: [AvengerDetectedVideo], others: [AvengerDetectedVideo]) {
        var resolved: [AvengerDetectedVideo] = [], seen = Set<String>()
        primaryUA = await MainActor.run { webView.customUserAgent ?? AvengerScripts.desktopUA }

        for item in detected {
            var enriched = item
            if !activeSrc.isEmpty && (item.url == activeSrc || activeSrc.contains(item.url) || item.url.contains(activeSrc)) {
                enriched.isActiveMatch = true
                if enriched.durationSeconds <= 0 && activeDuration > 0 { enriched.durationSeconds = activeDuration }
            }
            enriched.sourceGroup = item.url

            if item.format == "HLS", let u = URL(string: item.url) {
                let vars = await parseHLS(u, base: enriched)
                if !vars.isEmpty {
                    for v in vars where seen.insert(v.url).inserted { resolved.append(v) }
                    continue
                }
            }
            if seen.insert(enriched.url).inserted { resolved.append(enriched) }
        }

        // Flag short clips (< 25s) as likely ads whenever any longer video exists on the page
        let hasLongVideo = resolved.contains { $0.durationSeconds >= 25 } || activeDuration >= 25
        if hasLongVideo {
            for i in resolved.indices where resolved[i].durationSeconds > 0 && resolved[i].durationSeconds < 25 && !resolved[i].isActiveMatch {
                resolved[i].isLikelyAd = true
            }
        }

        let sortedNonAds = resolved.filter { !$0.isLikelyAd }.sorted { a, b in
            if a.isActiveMatch != b.isActiveMatch { return a.isActiveMatch }
            let aLong = a.durationSeconds >= 25, bLong = b.durationSeconds >= 25
            if aLong != bLong { return aLong }
            if abs(a.durationSeconds - b.durationSeconds) > 15 { return a.durationSeconds > b.durationSeconds }
            if a.sortScore != b.sortScore { return a.sortScore > b.sortScore }
            let aSz = a.estimatedBytes ?? 0, bSz = b.estimatedBytes ?? 0
            if aSz != bSz { return aSz > bSz }
            return a.detectedAt > b.detectedAt
        }
        let ads = resolved.filter { $0.isLikelyAd }

        guard let winner = sortedNonAds.first else { return ([], ads) }

        // Keep only streams belonging to the winning video (same HLS master OR matching duration)
        var mainGroup = sortedNonAds.filter { cand in
            if cand.sourceGroup == winner.sourceGroup { return true }
            if winner.isActiveMatch && cand.isActiveMatch { return true }
            if winner.durationSeconds > 0 && cand.durationSeconds > 0 && abs(cand.durationSeconds - winner.durationSeconds) <= 2.0 && cand.format == winner.format { return true }
            return false
        }
        let leftover = sortedNonAds.filter { c in !mainGroup.contains(c) } + ads

        mainGroup.sort { $0.sortScore > $1.sortScore }
        let snappedActive = avengerSnapRes(activeHeight)
        let topH = avengerSnapRes(mainGroup[0].sortScore <= 2160 && mainGroup[0].sortScore != 780 && mainGroup[0].sortScore != 650 ? mainGroup[0].sortScore : 0)
        let origH = max(snappedActive, topH)

        mainGroup[0].qualityLabel = origH > 0 ? "\(origH)p - Original" : "\(mainGroup[0].qualityLabel) - Original"
        if origH > 0 { mainGroup[0].sortScore = origH }
        mainGroup[0].isOriginal = true

        // Add compressed lower-res options for MP4 sources when server provides only Original
        let existingH = Set(mainGroup.map { avengerSnapRes($0.sortScore) }.filter { $0 > 0 })
        if let baseMP4 = mainGroup.first(where: { $0.format == "MP4" }) {
            let cap = origH > 0 ? origH : 1080
            for th in [1080, 720, 480, 360, 240] where th < cap && !existingH.contains(th) {
                var c = baseMP4
                c.qualityLabel = "\(th)p"; c.sortScore = th; c.isOriginal = false; c.targetCompressHeight = th
                if let est = baseMP4.estimatedBytes, est > 0, cap > 0 { c.estimatedBytes = max(100_000, Int64(Double(est) * pow(Double(th) / Double(cap), 1.65))) }
                mainGroup.append(c)
            }
        }

        mainGroup.sort { a, b in a.isOriginal != b.isOriginal ? a.isOriginal : a.sortScore > b.sortScore }
        return (mainGroup, leftover)
    }

    private func parseHLS(_ master: URL, base: AvengerDetectedVideo) async -> [AvengerDetectedVideo] {
        guard let (d, _) = try? await fetchBypass(master, ref: base.referer), let txt = String(data: d, encoding: .utf8), txt.contains("#EXTM3U") else { return [] }
        if !txt.contains("#EXT-X-STREAM-INF") {
            let dur = calcHLSDuration(txt)
            var single = base; if dur > 0 { single.durationSeconds = dur }; single.sourceGroup = master.absoluteString
            return [single]
        }

        var out: [AvengerDetectedVideo] = [], pending: String?
        for line in txt.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if line.hasPrefix("#EXT-X-STREAM-INF:") { pending = line }
            else if let info = pending, !line.isEmpty, !line.hasPrefix("#"), let u = URL(string: line, relativeTo: master)?.absoluteURL {
                let (lbl, sc) = hlsQuality(info)
                out.append(.init(title: base.title, url: u.absoluteString, qualityLabel: lbl, format: "HLS", referer: base.referer, sortScore: sc, estimatedBytes: nil, durationSeconds: base.durationSeconds, isLikelyAd: base.isLikelyAd, isActiveMatch: base.isActiveMatch, sourceGroup: master.absoluteString, detectedAt: base.detectedAt))
                pending = nil
            }
        }
        // Peek at first variant playlist once to learn the true video duration (flags short ad HLS streams)
        if !out.isEmpty, out[0].durationSeconds <= 0, let vu = URL(string: out[0].url), let (vd, _) = try? await fetchBypass(vu, ref: base.referer), let vt = String(data: vd, encoding: .utf8) {
            let dur = calcHLSDuration(vt)
            if dur > 0 { for i in out.indices { out[i].durationSeconds = dur } }
        }
        return out
    }

    private func hlsQuality(_ info: String) -> (String, Int) {
        if let r = info.range(of: "RESOLUTION=") {
            let dims = (info[r.upperBound...].split(separator: ",").first.map(String.init) ?? "").lowercased().split(separator: "x")
            if dims.count == 2, let h = Int(dims[1]) { let s = avengerSnapRes(h); let lh = s > 0 ? s : h; return ("\(lh)p", lh) }
        }
        if let r = info.range(of: "BANDWIDTH="), let bw = Int(info[r.upperBound...].split(separator: ",").first.map(String.init) ?? "") { return ("\(bw / 1000) kbps", bw / 10000) }
        return ("HLS", 780)
    }

    func start(_ opt: AvengerDetectedVideo, webView: WKWebView) {
        primaryUA = webView.customUserAgent ?? AvengerScripts.desktopUA
        let ext = opt.format == "WEBM" ? "webm" : "mp4", suf = opt.targetCompressHeight.map { "_\($0)p" } ?? ""
        let name = "\(sanitize(opt.title))\(suf)_\(Int(Date().timeIntervalSince1970)).\(ext)"
        let item = AvengerDownloadTaskItem(
            title: opt.title.isEmpty ? "Video" : opt.title,
            qualityLabel: opt.targetCompressHeight != nil ? "\(opt.qualityLabel) (Compressed)" : opt.qualityLabel,
            sourceURL: opt.url, refererURL: opt.referer, format: opt.format, localFileName: name,
            status: .downloading, progress: 0, downloadedBytes: 0, totalBytes: opt.estimatedBytes ?? 0,
            speedBytesPerSec: 0, statusNote: "Connecting...", errorMessage: nil, targetCompressHeight: opt.targetCompressHeight
        )
        items.insert(item, at: 0); launch(item.id)
    }

    func pause(_ id: UUID) { tasks[id]?.cancel(); tasks.removeValue(forKey: id); if let i = items.firstIndex(where: { $0.id == id }) { items[i].status = .paused; items[i].speedBytesPerSec = 0; items[i].statusNote = "Paused — tap Resume" } }
    func resume(_ id: UUID) { guard let i = items.firstIndex(where: { $0.id == id }), tasks[id] == nil else { return }; items[i].status = .downloading; items[i].errorMessage = nil; items[i].statusNote = "Resuming..."; launch(id) }
    func cancel(_ id: UUID) { tasks[id]?.cancel(); tasks.removeValue(forKey: id); cleanPartials(id); if let i = items.firstIndex(where: { $0.id == id }) { items[i].status = .cancelled; items[i].speedBytesPerSec = 0; items[i].statusNote = nil } }
    func delete(_ item: AvengerDownloadTaskItem) { tasks[item.id]?.cancel(); tasks.removeValue(forKey: item.id); cleanPartials(item.id); try? FileManager.default.removeItem(at: fileURL(for: item)); items.removeAll { $0.id == item.id } }
    private func cleanPartials(_ id: UUID) { try? FileManager.default.removeItem(at: partURL(id)); try? FileManager.default.removeItem(at: partialsDir.appendingPathComponent("HLS_\(id.uuidString)", isDirectory: true)) }

    private func launch(_ id: UUID) {
        guard let snap = items.first(where: { $0.id == id }), let url = URL(string: snap.sourceURL) else { return }
        tasks[id] = Task { [weak self] in
            guard let self = self else { return }
            let dst = self.downloadsDir.appendingPathComponent(snap.localFileName)
            do {
                if snap.format == "HLS" || snap.sourceURL.lowercased().contains(".m3u8") { try await self.downloadHLS(url, ref: snap.refererURL, dst: dst, id: id) }
                else { try await self.downloadDirect(url, ref: snap.refererURL, dst: dst, id: id) }
                let valid = try self.finalize(dst)
                let finalURL = await self.compressIfNeeded(valid, targetH: snap.targetCompressHeight, id: id)
                let finalSz = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? Int64) ?? 0
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[i].localFileName = finalURL.lastPathComponent; self.items[i].status = .completed; self.items[i].progress = 1.0
                        self.items[i].statusNote = nil; self.items[i].errorMessage = nil; self.items[i].speedBytesPerSec = 0
                        if finalSz > 0 { self.items[i].downloadedBytes = finalSz; self.items[i].totalBytes = finalSz }
                        self.promptSaveItem = self.items[i]
                    }
                    self.tasks.removeValue(forKey: id)
                }
            } catch is CancellationError {
                await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }), self.items[i].status == .downloading { self.items[i].status = .paused; self.items[i].speedBytesPerSec = 0 }; self.tasks.removeValue(forKey: id) }
            } catch {
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[i].speedBytesPerSec = 0
                        if avengerIsNetErr(error) { self.items[i].status = .waitingForNetwork; self.items[i].statusNote = "Connection lost — auto-resumes when online"; self.items[i].errorMessage = error.localizedDescription }
                        else if let e = error as? AvengerDLError, e.isBlock { self.items[i].status = .paused; self.items[i].statusNote = "Server blocked or expired"; self.items[i].errorMessage = e.localizedDescription }
                        else { self.items[i].status = .failed; self.items[i].statusNote = nil; self.items[i].errorMessage = error.localizedDescription }
                    }
                    self.tasks.removeValue(forKey: id)
                }
            }
        }
    }

    private func compressIfNeeded(_ input: URL, targetH: Int?, id: UUID) async -> URL {
        guard let h = targetH, AvengerMediaValidator.inspectFile(input) != .mpegTS, input.pathExtension.lowercased() != "ts" else { return input }
        let preset = h >= 1080 ? AVAssetExportPreset1920x1080 : h >= 720 ? AVAssetExportPreset1280x720 : h >= 480 ? AVAssetExportPreset640x480 : h >= 360 ? AVAssetExportPresetMediumQuality : AVAssetExportPresetLowQuality
        guard let exp = AVAssetExportSession(asset: AVURLAsset(url: input), presetName: preset) else { return input }
        let out = input.deletingLastPathComponent().appendingPathComponent("\(input.deletingPathExtension().lastPathComponent)_c\(h)p.mp4")
        try? FileManager.default.removeItem(at: out); exp.outputURL = out; exp.outputFileType = .mp4; exp.shouldOptimizeForNetworkUse = true
        await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i].status = .converting; self.items[i].progress = 0; self.items[i].speedBytesPerSec = 0; self.items[i].statusNote = "Compressing to \(h)p..." } }
        let poller = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000); let p = Double(exp.progress)
                await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }), self.items[i].status == .converting { self.items[i].progress = min(0.99, p); self.items[i].statusNote = "Compressing to \(h)p (\(Int(p * 100))%)..." } }
            }
        }
        let ok: Bool = await withCheckedContinuation { c in exp.exportAsynchronously { c.resume(returning: exp.status == .completed) } }
        poller.cancel()
        if ok, FileManager.default.fileExists(atPath: out.path) {
            try? FileManager.default.removeItem(at: input)
            let dest = input.deletingPathExtension().appendingPathExtension("mp4"); try? FileManager.default.removeItem(at: dest)
            return (try? FileManager.default.moveItem(at: out, to: dest)) != nil ? dest : out
        }
        try? FileManager.default.removeItem(at: out); return input
    }

    private func finalize(_ url: URL) throws -> URL {
        let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if sz < 4096 { try? FileManager.default.removeItem(at: url); throw AvengerDLError.badMedia("Empty/blocked file. Tap Refresh Link.") }
        switch AvengerMediaValidator.inspectFile(url) {
        case .invalidHTML: try? FileManager.default.removeItem(at: url); throw AvengerDLError.badMedia("Server sent HTML instead of video.")
        case .mpegTS:
            if url.pathExtension.lowercased() != "ts" { let ts = url.deletingPathExtension().appendingPathExtension("ts"); try? FileManager.default.removeItem(at: ts); try FileManager.default.moveItem(at: url, to: ts); return ts }
            return url
        case .webm:
            if url.pathExtension.lowercased() != "webm" { let w = url.deletingPathExtension().appendingPathExtension("webm"); try? FileManager.default.removeItem(at: w); try FileManager.default.moveItem(at: url, to: w); return w }
            return url
        default: return url
        }
    }

    private func downloadDirect(_ url: URL, ref: String, dst: URL, id: UUID) async throws {
        let pURL = partURL(id); var lastErr: Error = AvengerDLError.http(410)
        for (idx, prof) in AvengerBypass.all(ua: primaryUA).enumerated() {
            try Task.checkCancellation(); if idx > 0 { await setNote(id, "Bypassing: \(prof.name)...") }
            var retry = 0
            while retry < 3 {
                try Task.checkCancellation(); let req = await buildReq(url, ref: ref, prof: prof)
                do {
                    try await AvengerStreamWriter().stream(req: req, to: pURL) { [weak self] w, e, spd in
                        DispatchQueue.main.async {
                            guard let self = self, let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                            self.items[i].downloadedBytes = w; self.items[i].speedBytesPerSec = spd
                            if e > 0 { self.items[i].totalBytes = e; self.items[i].progress = min(0.98, Double(w) / Double(e)) }
                            self.items[i].statusNote = idx == 0 ? nil : "Bypass: \(prof.name)"
                        }
                    }
                    try? FileManager.default.removeItem(at: dst); try FileManager.default.moveItem(at: pURL, to: dst); return
                } catch is CancellationError { throw CancellationError() }
                catch {
                    lastErr = error
                    if avengerIsNetErr(error) {
                        retry += 1
                        if retry < 3 { await setNote(id, "Retrying (\(retry)/3)..."); try await Task.sleep(nanoseconds: UInt64(retry * 2) * 1_000_000_000); continue }
                        throw error
                    }
                    if case AvengerDLError.badMedia(_) = error { try? FileManager.default.removeItem(at: pURL) }
                    break
                }
            }
        }
        throw lastErr
    }

    private func downloadHLS(_ url: URL, ref: String, dst: URL, id: UUID) async throws {
        let (data, _) = try await fetchBypass(url, ref: ref)
        guard var txt = String(data: data, encoding: .utf8), txt.contains("#EXTM3U") else { throw AvengerDLError.badMedia("Invalid HLS playlist.") }
        var base = url
        if txt.contains("#EXT-X-STREAM-INF") {
            let fake = AvengerDetectedVideo(title: "Video", url: url.absoluteString, qualityLabel: "HLS", format: "HLS", referer: ref, sortScore: 780, estimatedBytes: nil)
            let vars = await parseHLS(url, base: fake)
            if let best = vars.sorted(by: { $0.sortScore > $1.sortScore }).first, let bu = URL(string: best.url) {
                base = bu; let (vd, _) = try await fetchBypass(bu, ref: ref); if let vt = String(data: vd, encoding: .utf8) { txt = vt }
            }
        }
        if txt.contains("#EXT-X-KEY") && !txt.contains("METHOD=NONE") { throw AvengerDLError.encrypted }
        var segs: [URL] = []
        for l in txt.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if l.hasPrefix("#EXT-X-MAP:"), let r = l.range(of: "URI=\"") {
                let tail = l[r.upperBound...]
                if let end = tail.firstIndex(of: "\""), let u = URL(string: String(tail[..<end]), relativeTo: base)?.absoluteURL { segs.append(u) }
            } else if !l.isEmpty && !l.hasPrefix("#"), let u = URL(string: l, relativeTo: base)?.absoluteURL { segs.append(u) }
        }
        guard !segs.isEmpty else { throw AvengerDLError.noSegments }

        let dir = hlsDir(id), total = segs.count; var done = 0, existing: Int64 = 0, pending: [Int] = []
        for i in 0..<total {
            let f = dir.appendingPathComponent("s_\(i).ts")
            if let sz = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int64), sz > 0 { done += 1; existing += sz } else { pending.append(i) }
        }
        let start = Date(); var sessBytes: Int64 = 0
        let cfg = URLSessionConfiguration.ephemeral; cfg.httpMaximumConnectionsPerHost = 6; cfg.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: cfg); defer { session.finishTasksAndInvalidate() }
        let profs = AvengerBypass.all(ua: primaryUA); var nextPos = 0

        try await withThrowingTaskGroup(of: Int64.self) { group in
            func add(_ idx: Int) {
                let u = segs[idx], f = dir.appendingPathComponent("s_\(idx).ts")
                group.addTask { try Task.checkCancellation(); let raw = try await self.fetchSeg(u, ref: ref, profs: profs, session: session); let clean = AvengerMediaValidator.cleanSegment(raw); try clean.write(to: f); return Int64(clean.count) }
            }
            while nextPos < min(3, pending.count) { add(pending[nextPos]); nextPos += 1 }
            for try await b in group {
                done += 1; sessBytes += b
                let tot = existing + sessBytes, prog = min(0.98, Double(done) / Double(total)), spd = Double(sessBytes) / max(0.25, Date().timeIntervalSince(start))
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[i].progress = prog; self.items[i].downloadedBytes = tot; self.items[i].totalBytes = Int64(Double(tot) / max(0.01, prog))
                        self.items[i].speedBytesPerSec = spd; self.items[i].statusNote = "Segment \(done)/\(total)"
                    }
                }
                if nextPos < pending.count { add(pending[nextPos]); nextPos += 1 }
            }
        }
        await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i].status = .merging; self.items[i].progress = 0.99; self.items[i].statusNote = "Combining segments..." } }
        try merge((0..<total).map { dir.appendingPathComponent("s_\($0).ts") }, into: dst); try? FileManager.default.removeItem(at: dir)
    }

    private func fetchSeg(_ u: URL, ref: String, profs: [AvengerBypass], session: URLSession) async throws -> Data {
        var last: Error = AvengerDLError.http(410)
        for p in profs {
            for att in 0..<2 {
                try Task.checkCancellation(); let req = await buildReq(u, ref: ref, prof: p)
                do {
                    let (d, r) = try await session.data(for: req)
                    if let h = r as? HTTPURLResponse {
                        if (200...299).contains(h.statusCode) {
                            if AvengerMediaValidator.isBadMime(h.value(forHTTPHeaderField: "Content-Type")) || AvengerMediaValidator.inspect(d) == .invalidHTML { last = AvengerDLError.badMedia("HTML segment"); break }
                            return d
                        }
                        last = AvengerDLError.http(h.statusCode); if [403, 410, 429, 503].contains(h.statusCode) { break }
                    } else { return d }
                } catch is CancellationError { throw CancellationError() }
                catch { last = error; if avengerIsNetErr(error) && att == 0 { try await Task.sleep(nanoseconds: 1_500_000_000); continue }; throw error }
            }
        }
        throw last
    }

    private func fetchBypass(_ u: URL, ref: String) async throws -> (Data, AvengerBypass) {
        var last: Error = AvengerDLError.http(410)
        for p in AvengerBypass.all(ua: primaryUA) {
            try Task.checkCancellation(); let req = await buildReq(u, ref: ref, prof: p)
            do {
                let (d, r) = try await URLSession.shared.data(for: req)
                if let h = r as? HTTPURLResponse {
                    if (200...299).contains(h.statusCode) { if AvengerMediaValidator.inspect(d) == .invalidHTML { last = AvengerDLError.badMedia("HTML response"); continue }; return (d, p) }
                    last = AvengerDLError.http(h.statusCode)
                } else { return (d, p) }
            } catch { last = error; if avengerIsNetErr(error) { throw error } }
        }
        throw last
    }

    private func buildReq(_ u: URL, ref: String, prof: AvengerBypass) async -> URLRequest {
        var r = URLRequest(url: u)
        r.setValue(prof.ua, forHTTPHeaderField: "User-Agent"); r.setValue("*/*", forHTTPHeaderField: "Accept"); r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        switch prof.ref {
        case .full: if !ref.isEmpty { r.setValue(ref, forHTTPHeaderField: "Referer") }
        case .root: if let ru = URL(string: ref), let sc = ru.scheme, let h = ru.host { r.setValue("\(sc)://\(h)/", forHTTPHeaderField: "Referer") }
        case .none: break
        }
        if prof.origin, let ru = URL(string: ref), let sc = ru.scheme, let h = ru.host { r.setValue("\(sc)://\(h)", forHTTPHeaderField: "Origin") }
        if prof.secFetch { r.setValue("video", forHTTPHeaderField: "Sec-Fetch-Dest"); r.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode") }
        if prof.cookies, let c = await cookieHeader(u) { r.setValue(c, forHTTPHeaderField: "Cookie") }
        return r
    }

    private func cookieHeader(_ u: URL) async -> String? {
        let all: [HTTPCookie] = await withCheckedContinuation { c in DispatchQueue.main.async { WKWebsiteDataStore.default().httpCookieStore.getAllCookies { c.resume(returning: $0) } } }
        let host = (u.host ?? "").lowercased()
        let m = all.filter { let d = $0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")); return host == d || host.hasSuffix("." + d) }
        return m.isEmpty ? nil : m.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private func merge(_ parts: [URL], into dst: URL) throws {
        try? FileManager.default.removeItem(at: dst)
        if parts.count == 1 { try FileManager.default.moveItem(at: parts[0], to: dst); return }
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let w = try FileHandle(forWritingTo: dst); defer { try? w.close() }
        for p in parts { let r = try FileHandle(forReadingFrom: p); defer { try? r.close() }; while let c = try r.read(upToCount: 1_048_576), !c.isEmpty { try w.write(contentsOf: c) } }
    }

    private func setNote(_ id: UUID, _ n: String) async { await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i].statusNote = n } } }
    private func sanitize(_ s: String) -> String { let c = s.components(separatedBy: CharacterSet(charactersIn: "/\\?%*|\"<>:")).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines); return c.isEmpty ? "Video" : String(c.prefix(40)) }
    private func load() {
        guard let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder().decode([AvengerDownloadTaskItem].self, from: d) else { return }
        items = v.map { var c = $0; if [.downloading, .merging, .converting].contains(c.status) { c.status = .paused; c.speedBytesPerSec = 0; c.statusNote = "Paused — tap Resume" }; return c }
    }
    private func save() { if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) } }
}

// MARK: - Tab & Store

private final class AvengerWeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: AvengerTab?
    init(_ t: AvengerTab) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive msg: WKScriptMessage) { target?.handleMessage(msg) }
}

final class AvengerTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate {
    let id = UUID(), isPrivate: Bool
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
    @Published var activeVideoHeight = 0
    @Published var activeVideoSrc = ""
    @Published var activeVideoDuration = 0.0
    @Published var isInWebFullscreen = false

    let webView: WKWebView
    var onHistory: ((String, String) -> Void)?, onOpenPicker: (() -> Void)?, onBlockedAd: (() -> Void)?, onBlockedPopup: ((String) -> Void)?
    var isDark: Bool, isMobile: Bool, isAdBlock: Bool, isPopBlock: Bool
    private var obs: [NSKeyValueObservation] = [], lastY: CGFloat = 0, userHost: String?

    init(isPrivate: Bool, dark: Bool, mobile: Bool, adBlock: Bool, popBlock: Bool) {
        self.isPrivate = isPrivate; self.isDark = dark; self.isMobile = mobile; self.isAdBlock = adBlock; self.isPopBlock = popBlock
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true; cfg.allowsPictureInPictureMediaPlayback = true; cfg.allowsAirPlayForMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = !popBlock
        cfg.defaultWebpagePreferences.preferredContentMode = mobile ? .mobile : .desktop
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        if isPrivate { cfg.websiteDataStore = .nonPersistent() }
        self.webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        webView.configuration.userContentController.add(AvengerWeakHandler(self), name: "avengerVideo")
        configureScripts()
        webView.navigationDelegate = self; webView.uiDelegate = self; webView.scrollView.delegate = self
        webView.allowsBackForwardNavigationGestures = true; webView.isOpaque = false; webView.backgroundColor = .systemBackground
        webView.customUserAgent = mobile ? nil : AvengerScripts.desktopUA
        obs = [
            webView.observe(\.canGoBack, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.isLoading = w.isLoading } },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.estimatedProgress = w.estimatedProgress } },
            webView.observe(\.fullscreenState, options: [.new]) { [weak self] w, _ in
                DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.2)) { self?.isInWebFullscreen = (w.fullscreenState == .enteringFullscreen || w.fullscreenState == .inFullscreen) } }
            },
            webView.observe(\.title, options: [.new]) { [weak self] w, _ in
                DispatchQueue.main.async { guard let s = self, !s.isStartPage else { return }; let t = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines); s.title = t.isEmpty ? s.displayHost : t }
            },
            webView.observe(\.url, options: [.new]) { [weak self] w, _ in
                DispatchQueue.main.async {
                    guard let s = self, let u = w.url, !s.isStartPage else { return }
                    if s.urlString != u.absoluteString { s.detectedVideos.removeAll(); s.activeVideoHeight = 0; s.activeVideoSrc = ""; s.activeVideoDuration = 0 }
                    s.urlString = u.absoluteString; s.displayHost = Self.cleanHost(u)
                }
            }
        ]
    }
    deinit { webView.configuration.userContentController.removeScriptMessageHandler(forName: "avengerVideo") }

    func configureScripts() {
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts(); ucc.removeAllContentRuleLists()
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = !isPopBlock
        webView.configuration.preferences.isElementFullscreenEnabled = true
        if !isMobile { ucc.addUserScript(WKUserScript(source: AvengerScripts.desktopSpoofJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
        ucc.addUserScript(WKUserScript(source: AvengerScripts.fullscreenBridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if isPopBlock { ucc.addUserScript(WKUserScript(source: AvengerScripts.popUpBlockerJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
        if isAdBlock {
            ucc.addUserScript(WKUserScript(source: AvengerScripts.adBlockerJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            AvengerAdBlockerEngine.shared.prepareRuleList { [weak self] list in
                guard let s = self, s.isAdBlock, let list = list else { return }
                s.webView.configuration.userContentController.add(list)
            }
        }
        ucc.addUserScript(WKUserScript(source: AvengerScripts.videoSnifferJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: AvengerScripts.videoOverlayJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    }

    func updateProtection(ad: Bool, pop: Bool) { isAdBlock = ad; isPopBlock = pop; configureScripts(); if !isStartPage { webView.reload() } }
    func enterFullscreen() { webView.evaluateJavaScript("if (window.__avengerEnterVideoFullscreen) window.__avengerEnterVideoFullscreen();", completionHandler: nil) }
    func refreshVideos() {
        detectedVideos.removeAll(); activeVideoHeight = 0; activeVideoSrc = ""; activeVideoDuration = 0
        webView.evaluateJavaScript("if (window.__avengerResetAndRescan) window.__avengerResetAndRescan();", completionHandler: nil)
    }

    func handleMessage(_ msg: WKScriptMessage) {
        guard let b = msg.body as? [String: Any], let t = b["type"] as? String else { return }
        switch t {
        case "stream":
            guard let u = b["url"] as? String, !u.isEmpty else { return }
            let q = (b["quality"] as? String) ?? "Direct Video", f = (b["format"] as? String) ?? "MP4"
            let title = (b["title"] as? String) ?? self.title, ref = (b["referer"] as? String) ?? self.urlString
            let sz = (b["size"] as? NSNumber)?.int64Value ?? 0, dur = (b["duration"] as? NSNumber)?.doubleValue ?? 0, ad = (b["isAd"] as? Bool) ?? false
            let det = AvengerDetectedVideo(title: title, url: u, qualityLabel: q, format: f, referer: ref, sortScore: Self.qScore(q, f), estimatedBytes: sz > 0 ? sz : nil, durationSeconds: dur, isLikelyAd: ad, sourceGroup: u)
            DispatchQueue.main.async {
                if let i = self.detectedVideos.firstIndex(where: { $0.url == u }) {
                    if dur > 0 { self.detectedVideos[i].durationSeconds = dur; self.detectedVideos[i].isLikelyAd = ad }
                    if sz > 0 && (self.detectedVideos[i].estimatedBytes ?? 0) == 0 { self.detectedVideos[i].estimatedBytes = sz }
                } else { self.detectedVideos.append(det) }
            }
        case "openPicker":
            let vh = (b["videoHeight"] as? NSNumber)?.intValue ?? 0
            let src = (b["activeSrc"] as? String) ?? ""
            let dur = (b["activeDuration"] as? NSNumber)?.doubleValue ?? 0
            DispatchQueue.main.async { self.activeVideoHeight = vh; self.activeVideoSrc = src; self.activeVideoDuration = dur; self.onOpenPicker?() }
        case "clearStreams": DispatchQueue.main.async { self.detectedVideos.removeAll() }
        case "blockedAd": DispatchQueue.main.async { self.onBlockedAd?() }
        case "blockedPopup": DispatchQueue.main.async { self.onBlockedPopup?((b["detail"] as? String) ?? "Pop-up") }
        default: break
        }
    }

    private static func qScore(_ q: String, _ f: String) -> Int {
        let l = q.lowercased()
        if l.contains("2160") || l.contains("4k") { return 2160 }; if l.contains("1440") { return 1440 }
        if l.contains("1080") { return 1080 }; if l.contains("720") { return 720 }
        if l.contains("480") { return 480 }; if l.contains("360") { return 360 }; if l.contains("240") { return 240 }
        return f == "HLS" ? 780 : 650
    }
    static func cleanHost(_ u: URL) -> String { guard let h = u.host else { return u.absoluteString }; return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }

    private func buildReq(_ u: URL) -> URLRequest {
        var fu = u
        if !isMobile, var c = URLComponents(url: u, resolvingAgainstBaseURL: false), let h = c.host, h.lowercased().hasPrefix("m.") {
            c.host = "www." + String(h.dropFirst(2)); if let nu = c.url { fu = nu }
        }
        var r = URLRequest(url: fu)
        if !isMobile { r.setValue(AvengerScripts.desktopUA, forHTTPHeaderField: "User-Agent"); r.setValue("?0", forHTTPHeaderField: "Sec-CH-UA-Mobile"); r.setValue("\"Windows\"", forHTTPHeaderField: "Sec-CH-UA-Platform") }
        return r
    }

    func loadInput(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        let u: URL? = (t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://")) ? URL(string: t)
            : (!t.contains(" ") && (t.contains(".") || t.lowercased().hasPrefix("localhost"))) ? URL(string: "https://\(t)")
            : URL(string: "https://www.google.com/search?q=\(t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t)")
        guard let target = u else { return }
        userHost = target.host?.lowercased(); isStartPage = false; isScrolledCompact = false
        detectedVideos.removeAll(); activeVideoHeight = 0; activeVideoSrc = ""; activeVideoDuration = 0
        urlString = target.absoluteString; displayHost = Self.cleanHost(target); title = displayHost
        webView.load(buildReq(target))
    }

    func goHome() { webView.stopLoading(); isStartPage = true; isScrolledCompact = false; isInWebFullscreen = false; detectedVideos.removeAll(); activeVideoHeight = 0; activeVideoSrc = ""; activeVideoDuration = 0; title = "Start Page"; urlString = ""; displayHost = "" }
    func goBackOrHome() { if webView.canGoBack { webView.goBack() } else { goHome() } }
    func applyDark(_ on: Bool) { isDark = on; guard !isStartPage else { return }; webView.evaluateJavaScript(on ? AvengerScripts.darkModeOnJS : AvengerScripts.darkModeOffJS, completionHandler: nil) }
    func applyMobile(_ on: Bool) {
        isMobile = on; webView.configuration.defaultWebpagePreferences.preferredContentMode = on ? .mobile : .desktop
        webView.customUserAgent = on ? nil : AvengerScripts.desktopUA; configureScripts()
        if !isStartPage { detectedVideos.removeAll(); activeVideoHeight = 0; if let u = webView.url { webView.load(buildReq(u)) } else { webView.reload() } }
    }
    func captureSnapshot() {
        guard !isStartPage, webView.bounds.width > 10, webView.bounds.height > 10 else { return }
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { [weak self] img, _ in if let img = img { DispatchQueue.main.async { self?.snapshot = img } } }
    }

    func webView(_ wv: WKWebView, decidePolicyFor nav: WKNavigationAction, preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = isMobile ? .mobile : .desktop; preferences.allowsContentJavaScript = true
        if let u = nav.request.url {
            let main = nav.targetFrame?.isMainFrame ?? false, h = (u.host ?? "").lowercased()
            if !main && isAdBlock && AvengerAdBlockerEngine.isAdOrPopupURL(u) { DispatchQueue.main.async { self.onBlockedAd?() }; decisionHandler(.cancel, preferences); return }
            if main && isPopBlock && AvengerAdBlockerEngine.isAdOrPopupURL(u) && h != userHost { DispatchQueue.main.async { self.onBlockedPopup?(h) }; decisionHandler(.cancel, preferences); return }
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ wv: WKWebView, didFinish nav: WKNavigation!) {
        if !isMobile { wv.evaluateJavaScript(AvengerScripts.desktopSpoofJS, completionHandler: nil) }
        wv.evaluateJavaScript(AvengerScripts.fullscreenBridgeJS, completionHandler: nil)
        if isPopBlock { wv.evaluateJavaScript(AvengerScripts.popUpBlockerJS, completionHandler: nil) }
        if isAdBlock { wv.evaluateJavaScript(AvengerScripts.adBlockerJS, completionHandler: nil) }
        wv.evaluateJavaScript(AvengerScripts.videoOverlayJS, completionHandler: nil)
        if isDark { wv.evaluateJavaScript(AvengerScripts.darkModeOnJS, completionHandler: nil) }
        guard !isPrivate, !isStartPage, let u = wv.url?.absoluteString else { return }
        onHistory?((wv.title ?? "").isEmpty ? displayHost : (wv.title ?? displayHost), u)
    }

    func webView(_ wv: WKWebView, createWebViewWith cfg: WKWebViewConfiguration, for nav: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if isPopBlock { DispatchQueue.main.async { self.onBlockedPopup?(nav.request.url?.host ?? "Pop-up") }; return nil }
        if nav.targetFrame == nil, let u = nav.request.url { wv.load(buildReq(u)) }
        return nil
    }

    func scrollViewDidScroll(_ sv: UIScrollView) {
        guard !isStartPage, !isInWebFullscreen else { return }
        let y = sv.contentOffset.y, d = y - lastY
        if y > 60 && d > 14 && !isScrolledCompact { DispatchQueue.main.async { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { self.isScrolledCompact = true } } }
        else if (d < -14 || y <= 10) && isScrolledCompact { DispatchQueue.main.async { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { self.isScrolledCompact = false } } }
        lastY = y
    }
}

final class AvengerBrowserStore: ObservableObject {
    @Published var normalTabs: [AvengerTab] = []
    @Published var privateTabs: [AvengerTab] = []
    @Published var isPrivateMode = false { didSet { bindActive() } }
    @Published var activeNormalID: UUID
    @Published var activePrivateID: UUID
    @Published var startSection: AvengerStartSection = .favorites
    @Published var favorites: [AvengerFavorite] = [] { didSet { save(favorites, "av_fav_v2") } }
    @Published var history: [AvengerHistoryEntry] = [] { didSet { save(history, "av_hist_v2") } }
    @Published var readingList: [AvengerReadingItem] = [] { didSet { save(readingList, "av_read_v2") } }
    @Published var adaptiveDark: Bool { didSet { UserDefaults.standard.set(adaptiveDark, forKey: "av_dark_v2"); allTabs.forEach { $0.applyDark(adaptiveDark) } } }
    @Published var isMobileMode = false { didSet { allTabs.forEach { $0.applyMobile(isMobileMode) } } }
    @Published var adBlocker: Bool { didSet { UserDefaults.standard.set(adBlocker, forKey: "av_ad_v1"); allTabs.forEach { $0.updateProtection(ad: adBlocker, pop: popUpBlocker) } } }
    @Published var popUpBlocker: Bool { didSet { UserDefaults.standard.set(popUpBlocker, forKey: "av_pop_v1"); allTabs.forEach { $0.updateProtection(ad: adBlocker, pop: popUpBlocker) } } }
    @Published var showWhatsNew: Bool { didSet { UserDefaults.standard.set(showWhatsNew, forKey: "av_wn_v2") } }
    @Published var showAllFavorites = true
    @Published var showVideoPicker = false
    @Published var blockedAds = 0
    @Published var blockedPopups = 0
    @Published var toastMsg: String?

    private var activeObs: AnyCancellable?, toastWork: DispatchWorkItem?
    private var allTabs: [AvengerTab] { normalTabs + privateTabs }
    var currentTabs: [AvengerTab] { isPrivateMode ? privateTabs : normalTabs }
    var activeTab: AvengerTab { isPrivateMode ? (privateTabs.first(where: { $0.id == activePrivateID }) ?? privateTabs[0]) : (normalTabs.first(where: { $0.id == activeNormalID }) ?? normalTabs[0]) }

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback); try? AVAudioSession.sharedInstance().setActive(true)
        let d = UserDefaults.standard.bool(forKey: "av_dark_v2"), wn = UserDefaults.standard.object(forKey: "av_wn_v2") as? Bool ?? true
        let ad = UserDefaults.standard.object(forKey: "av_ad_v1") as? Bool ?? true, pop = UserDefaults.standard.object(forKey: "av_pop_v1") as? Bool ?? true
        adaptiveDark = d; showWhatsNew = wn; adBlocker = ad; popUpBlocker = pop; isMobileMode = false
        AvengerAdBlockerEngine.shared.prepareRuleList { _ in }
        let n0 = AvengerTab(isPrivate: false, dark: d, mobile: false, adBlock: ad, popBlock: pop)
        let p0 = AvengerTab(isPrivate: true, dark: d, mobile: false, adBlock: ad, popBlock: pop)
        normalTabs = [n0]; privateTabs = [p0]; activeNormalID = n0.id; activePrivateID = p0.id
        loadData(); wire(n0); wire(p0); bindActive()
    }

    private func bindActive() { activeObs = activeTab.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() } }
    private func wire(_ t: AvengerTab) {
        if !t.isPrivate { t.onHistory = { [weak self] ti, u in DispatchQueue.main.async { self?.recordHistory(ti, u) } } }
        t.onOpenPicker = { [weak self] in DispatchQueue.main.async { self?.showVideoPicker = true } }
        t.onBlockedAd = { [weak self] in DispatchQueue.main.async { self?.blockedAds += 1 } }
        t.onBlockedPopup = { [weak self] _ in
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.blockedPopups += 1; s.toastWork?.cancel()
                withAnimation { s.toastMsg = "Blocked pop-up" }
                let w = DispatchWorkItem { [weak self] in withAnimation { self?.toastMsg = nil } }
                s.toastWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: w)
            }
        }
    }

    func select(_ t: AvengerTab) { if isPrivateMode { activePrivateID = t.id } else { activeNormalID = t.id }; bindActive() }
    @discardableResult func newTab(priv: Bool? = nil) -> AvengerTab {
        let p = priv ?? isPrivateMode
        let t = AvengerTab(isPrivate: p, dark: adaptiveDark, mobile: isMobileMode, adBlock: adBlocker, popBlock: popUpBlocker)
        wire(t); if p { privateTabs.append(t); activePrivateID = t.id } else { normalTabs.append(t); activeNormalID = t.id }
        bindActive(); return t
    }
    func close(_ t: AvengerTab) {
        if t.isPrivate { privateTabs.removeAll { $0.id == t.id }; if privateTabs.isEmpty { _ = newTab(priv: true) } else if activePrivateID == t.id { activePrivateID = privateTabs.last!.id } }
        else { normalTabs.removeAll { $0.id == t.id }; if normalTabs.isEmpty { _ = newTab(priv: false) } else if activeNormalID == t.id { activeNormalID = normalTabs.last!.id } }
        bindActive()
    }
    func closeAll() { if isPrivateMode { privateTabs.removeAll(); _ = newTab(priv: true) } else { normalTabs.removeAll(); _ = newTab(priv: false) } }
    func addFav(_ title: String, _ url: String) {
        let pal = ["#00A884", "#E91E63", "#FF6B00", "#1E88E5", "#F9A825", "#8E24AA", "#455A64", "#D81B60"]
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.lowercased().hasPrefix("http://") && !u.lowercased().hasPrefix("https://") { u = "https://\(u)" }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites.append(.init(title: t.isEmpty ? u : t, url: u, colorHex: pal[favorites.count % pal.count]))
    }
    func addRead(_ t: String, _ u: String) { guard !u.isEmpty else { return }; readingList.removeAll { $0.url == u }; readingList.insert(.init(title: t.isEmpty ? u : t, url: u, addedDate: Date()), at: 0) }
    func recordHistory(_ t: String, _ u: String) { guard !u.isEmpty, u != "about:blank", history.first?.url != u else { return }; history.insert(.init(title: t, url: u, date: Date()), at: 0); if history.count > 200 { history = Array(history.prefix(200)) } }

    private func loadData() {
        if let d = UserDefaults.standard.data(forKey: "av_fav_v2"), let v = try? JSONDecoder().decode([AvengerFavorite].self, from: d), !v.isEmpty { favorites = v }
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
        if let d = UserDefaults.standard.data(forKey: "av_hist_v2"), let v = try? JSONDecoder().decode([AvengerHistoryEntry].self, from: d) { history = v }
        if let d = UserDefaults.standard.data(forKey: "av_read_v2"), let v = try? JSONDecoder().decode([AvengerReadingItem].self, from: d) { readingList = v }
    }
    private func save<T: Encodable>(_ v: T, _ k: String) { if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: k) } }
}

// MARK: - UIKit Bridges

private struct AvengerWebViewBox: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.backgroundColor = .clear; put(webView, v); return v }
    func updateUIView(_ v: UIView, context: Context) { if v.subviews.first !== webView { v.subviews.forEach { $0.removeFromSuperview() }; put(webView, v) } }
    private func put(_ w: WKWebView, _ c: UIView) {
        w.removeFromSuperview(); w.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(w)
        NSLayoutConstraint.activate([w.topAnchor.constraint(equalTo: c.topAnchor), w.bottomAnchor.constraint(equalTo: c.bottomAnchor), w.leadingAnchor.constraint(equalTo: c.leadingAnchor), w.trailingAnchor.constraint(equalTo: c.trailingAnchor)])
    }
}

private struct AvengerAddressField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var onCommit: () -> Void
    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField(); tf.delegate = context.coordinator; tf.textColor = .white; tf.tintColor = .systemBlue
        tf.font = .systemFont(ofSize: 16); tf.keyboardType = .webSearch; tf.returnKeyType = .go
        tf.autocapitalizationType = .none; tf.autocorrectionType = .no; tf.clearButtonMode = .whileEditing
        tf.attributedPlaceholder = NSAttributedString(string: "Search or enter website name", attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.6)])
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.addTarget(context.coordinator, action: #selector(Coordinator.chg(_:)), for: .editingChanged)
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
        @objc func chg(_ tf: UITextField) { p.text = tf.text ?? "" }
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
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forExporting: [url], asCopy: true); p.shouldShowFileExtensions = true; return p
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
}

private struct AvengerPlayerSheet: UIViewControllerRepresentable {
    let url: URL
    final class Coordinator { var srv: AvengerLocalTSServer?; deinit { srv?.stop() } }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback); try? AVAudioSession.sharedInstance().setActive(true)
        let vc = AVPlayerViewController(); var playURL = url
        if AvengerMediaValidator.inspectFile(url) == .mpegTS || url.pathExtension.lowercased() == "ts" {
            let s = AvengerLocalTSServer(); if let hls = s.start(for: url) { context.coordinator.srv = s; playURL = hls }
        }
        let pl = AVPlayer(url: playURL); vc.player = pl; pl.play(); return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) { vc.player?.pause(); vc.player = nil; coordinator.srv?.stop(); coordinator.srv = nil }
}

// MARK: - Sheets

private struct AvengerSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: AvengerBrowserStore
    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Ad & Pop-Up Protection")) {
                    Toggle(isOn: $vm.adBlocker) { Label("Ad Blocker (All Sites & YouTube)", systemImage: "shield.lefthalf.filled") }
                    Toggle(isOn: $vm.popUpBlocker) { Label("Pop-Up & Redirect Blocker", systemImage: "hand.raised.fill") }
                    HStack { Text("Ads Blocked"); Spacer(); Text("\(vm.blockedAds)").fontWeight(.semibold).foregroundColor(.green) }
                    HStack { Text("Pop-Ups Blocked"); Spacer(); Text("\(vm.blockedPopups)").fontWeight(.semibold).foregroundColor(.blue) }
                }
                Section(header: Text("Browsing & Video")) {
                    Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode (Off = Desktop PC Default)", systemImage: "iphone") }
                    Toggle(isOn: $vm.adaptiveDark) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
                    HStack { Label("Full-Screen Video (YouTube & All Sites)", systemImage: "arrow.up.left.and.arrow.down.right"); Spacer(); Text("Enabled").font(.caption.bold()).foregroundColor(.green) }
                }
                Section {
                    Button(role: .destructive) { vm.history.removeAll() } label: { Label("Clear Browsing History", systemImage: "trash") }
                    Button { vm.blockedAds = 0; vm.blockedPopups = 0 } label: { Label("Reset Blocked Counters", systemImage: "arrow.counterclockwise") }
                }
            }
            .navigationTitle("Browser Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct AvengerVideoPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tab: AvengerTab
    @ObservedObject var dl: AvengerDownloadManager
    var onOpenDownloads: () -> Void
    @State private var mainOptions: [AvengerDetectedVideo] = []
    @State private var otherOptions: [AvengerDetectedVideo] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { Task { await reload() } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.clockwise.circle.fill").font(.title2).foregroundColor(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Refresh Video List (Skip Ad)").font(.subheadline.bold()).foregroundColor(.primary)
                                Text("Wait for any ad to finish, then tap here to scan the real video").font(.caption).foregroundColor(.secondary)
                            }
                            Spacer(); if loading { ProgressView() }
                        }
                    }
                }
                if loading {
                    HStack(spacing: 10) { ProgressView(); Text("Checking real video duration & qualities...").font(.subheadline).foregroundColor(.secondary) }
                } else if mainOptions.isEmpty && otherOptions.isEmpty {
                    Text("Play the real video for 2 seconds, then tap Refresh above.").font(.subheadline).foregroundColor(.secondary)
                } else {
                    if !mainOptions.isEmpty {
                        Section(header: Text("Main Video — Available Resolutions")) {
                            ForEach(mainOptions) { optRow($0) }
                        }
                    }
                    if !otherOptions.isEmpty {
                        Section(header: Text("Other / Short Clips (Possible Ads)")) {
                            ForEach(otherOptions) { optRow($0) }
                        }
                    }
                }
            }
            .navigationTitle("Download Video").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                    Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenDownloads() } } label: { Image(systemName: "arrow.down.circle") }
                }
            }
            .refreshable { await reload() }
            .task { await loadResolved() }
        }
    }

    private func optRow(_ opt: AvengerDetectedVideo) -> some View {
        Button {
            dl.start(opt, webView: tab.webView); dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenDownloads() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.title2)
                    .foregroundColor(opt.isLikelyAd ? .orange : (opt.targetCompressHeight != nil ? .green : .blue))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(opt.qualityLabel).font(.headline).foregroundColor(.primary)
                        if opt.isActiveMatch {
                            Text("Playing").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.purple.opacity(0.22))).foregroundColor(.purple)
                        }
                        if opt.targetCompressHeight != nil {
                            Text("Compressed").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.green.opacity(0.22))).foregroundColor(.green)
                        }
                        if opt.isLikelyAd {
                            Text("Ad / Short").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.25))).foregroundColor(.orange)
                        }
                    }
                    HStack(spacing: 8) {
                        Text(opt.format).font(.caption.bold()).foregroundColor(.blue)
                        let dur = avengerFmtDur(opt.durationSeconds)
                        if !dur.isEmpty { Text(dur).font(.caption.bold()).foregroundColor(.green) }
                        if let b = opt.estimatedBytes, b > 0 { Text(opt.targetCompressHeight != nil ? "~\(avengerFmtBytes(b))" : avengerFmtBytes(b)).font(.caption).foregroundColor(.secondary) }
                    }
                }
                Spacer()
            }
        }
    }

    private func loadResolved() async {
        loading = true
        let res = await dl.resolveOptions(from: tab.detectedVideos, activeSrc: tab.activeVideoSrc, activeDuration: tab.activeVideoDuration, activeHeight: tab.activeVideoHeight, webView: tab.webView)
        mainOptions = res.main; otherOptions = res.others; loading = false
    }

    private func reload() async {
        loading = true; await MainActor.run { tab.refreshVideos() }
        try? await Task.sleep(nanoseconds: 750_000_000)
        await loadResolved()
    }
}

private struct AvengerDownloadsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var dl: AvengerDownloadManager
    var onOpenSource: (String) -> Void
    @State private var expItem: AvengerExportURL?
    @State private var playItem: AvengerExportURL?

    var body: some View {
        NavigationStack {
            List {
                if !dl.isNetworkOnline { Label("Offline — downloads auto-resume when online.", systemImage: "wifi.slash").font(.caption).foregroundColor(.orange) }
                if dl.items.isEmpty {
                    VStack(spacing: 8) { Image(systemName: "arrow.down.circle").font(.largeTitle).foregroundColor(.secondary); Text("No Downloads Yet").font(.headline) }
                        .frame(maxWidth: .infinity).padding(.vertical, 32).listRowBackground(Color.clear)
                } else {
                    ForEach(dl.items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.headline).lineLimit(2)
                                    Text("\(item.qualityLabel) • \(item.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundColor(.secondary)
                                }
                                Spacer(); badge(item)
                            }
                            if [.downloading, .merging, .converting].contains(item.status) {
                                ProgressView(value: item.progress).tint(item.status == .converting ? .green : .blue)
                                HStack {
                                    Text(item.statusNote ?? "\(avengerFmtBytes(item.downloadedBytes)) / \(item.totalBytes > 0 ? avengerFmtBytes(item.totalBytes) : "...")").font(.caption2).foregroundColor(.secondary).lineLimit(1)
                                    Spacer()
                                    if item.status == .downloading { Text(avengerFmtSpeed(item.speedBytesPerSec)).font(.caption2.bold()).foregroundColor(.blue) }
                                }
                                if item.status == .downloading {
                                    HStack(spacing: 10) {
                                        Button { dl.pause(item.id) } label: { Label("Pause", systemImage: "pause.fill").font(.caption.bold()) }.buttonStyle(.bordered)
                                        Button(role: .destructive) { dl.cancel(item.id) } label: { Label("Cancel", systemImage: "xmark").font(.caption.bold()) }.buttonStyle(.bordered)
                                    }
                                }
                            } else if [.paused, .waitingForNetwork, .failed, .cancelled].contains(item.status) {
                                if item.progress > 0 { ProgressView(value: item.progress).tint(.orange) }
                                if let n = item.statusNote { Text(n).font(.caption).foregroundColor(.orange) }
                                if let e = item.errorMessage { Text(e).font(.caption2).foregroundColor(.red) }
                                HStack(spacing: 10) {
                                    Button { dl.resume(item.id) } label: { Label("Resume", systemImage: "play.fill").font(.caption.bold()) }.buttonStyle(.borderedProminent)
                                    if !item.refererURL.isEmpty { Button { dismiss(); onOpenSource(item.refererURL) } label: { Label("Refresh Link", systemImage: "arrow.clockwise").font(.caption.bold()) }.buttonStyle(.bordered) }
                                    Spacer(); if item.downloadedBytes > 0 { Text("\(avengerFmtBytes(item.downloadedBytes)) saved").font(.caption2).foregroundColor(.secondary) }
                                }
                            } else if item.status == .completed {
                                HStack(spacing: 10) {
                                    Button { playItem = AvengerExportURL(url: dl.fileURL(for: item)) } label: { Label("Play", systemImage: "play.fill").font(.caption.bold()) }.buttonStyle(.borderedProminent)
                                    Button { expItem = AvengerExportURL(url: dl.fileURL(for: item)) } label: { Label("Save to Files", systemImage: "folder.badge.plus").font(.caption.bold()) }.buttonStyle(.bordered)
                                    Spacer(); if item.totalBytes > 0 { Text(avengerFmtBytes(item.totalBytes)).font(.caption).foregroundColor(.secondary) }
                                }
                            }
                        }.padding(.vertical, 6)
                        .swipeActions { Button(role: .destructive) { dl.delete(item) } label: { Label("Delete", systemImage: "trash") } }
                    }
                }
            }
            .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $expItem) { AvengerFileExportPicker(url: $0.url) }
            .sheet(item: $playItem) { AvengerPlayerSheet(url: $0.url) }
        }
    }

    @ViewBuilder private func badge(_ item: AvengerDownloadTaskItem) -> some View {
        switch item.status {
        case .downloading: Text("\(Int(item.progress * 100))%").font(.caption.bold()).foregroundColor(.blue)
        case .converting: Text("Compressing").font(.caption.bold()).foregroundColor(.green)
        case .paused: Image(systemName: "pause.circle.fill").foregroundColor(.orange)
        case .waitingForNetwork: Image(systemName: "wifi.exclamationmark").foregroundColor(.orange)
        case .merging: Text("Finalizing").font(.caption.bold()).foregroundColor(.orange)
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
        case .cancelled: Text("Cancelled").font(.caption).foregroundColor(.secondary)
        }
    }
}

private struct AvengerAddFavSheet: View {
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

// MARK: - Start Page & Tab Switcher

private struct AvengerWallpaper: View {
    var priv: Bool
    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: priv ? [Color(avengerHex: "#1C1F2B"), Color(avengerHex: "#12141C")] : [Color(avengerHex: "#D6A3AD"), Color(avengerHex: "#452336"), Color(avengerHex: "#4B5D6B")], startPoint: .topLeading, endPoint: .bottomTrailing)
                Path { p in
                    p.move(to: .init(x: g.size.width * 0.72, y: 0)); p.addLine(to: .init(x: g.size.width, y: 0))
                    p.addLine(to: .init(x: g.size.width, y: g.size.height)); p.addLine(to: .init(x: g.size.width * 0.18, y: g.size.height)); p.closeSubpath()
                }.fill(LinearGradient(colors: priv ? [Color(avengerHex: "#2C3245").opacity(0.6), Color(avengerHex: "#181C26").opacity(0.9)] : [Color(avengerHex: "#3B1F30").opacity(0.85), Color(avengerHex: "#5A6C7A").opacity(0.75)], startPoint: .top, endPoint: .bottom))
            }
        }.ignoresSafeArea()
    }
}

private struct AvengerFavTile: View {
    let item: AvengerFavorite; var size: CGFloat = 68
    private var favURL: URL? { URL(string: item.url)?.host.flatMap { URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\($0)") } }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Color(avengerHex: item.colorHex))
            if let u = favURL {
                AsyncImage(url: u) { ph in
                    if case .success(let img) = ph { ZStack { RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Color.white); img.resizable().scaledToFit().frame(width: size * 0.62, height: size * 0.62) } }
                    else { Text(String(item.title.prefix(1)).uppercased()).font(.system(size: size * 0.45, weight: .semibold, design: .rounded)).foregroundColor(.white) }
                }
            } else { Text(String(item.title.prefix(1)).uppercased()).font(.system(size: size * 0.45, weight: .semibold, design: .rounded)).foregroundColor(.white) }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)).shadow(color: Color.black.opacity(0.22), radius: 5, x: 0, y: 3)
    }
}

private struct AvengerStartPage: View {
    @ObservedObject var vm: AvengerBrowserStore
    @ObservedObject var dl: AvengerDownloadManager
    var onOpen: (String) -> Void, onAddFav: () -> Void, onSettings: () -> Void, onExport: (URL) -> Void, onPlay: (URL) -> Void
    @State private var histSearch = ""

    var body: some View {
        ZStack {
            AvengerWallpaper(priv: vm.isPrivateMode)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        ForEach(AvengerStartSection.allCases, id: \.self) { sec in
                            Button { withAnimation { vm.startSection = sec } } label: {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: sec.iconName).font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                                        .frame(maxWidth: .infinity).frame(height: 38)
                                        .background(Capsule().fill(vm.startSection == sec ? Color.black.opacity(0.28) : Color.clear))
                                    if sec == .downloads && dl.activeCount > 0 { Circle().fill(Color.blue).frame(width: 8, height: 8).offset(x: -8, y: 6) }
                                }
                            }
                        }
                    }.padding(4).avGlassCapsule()
                    Button(action: onSettings) {
                        Image(systemName: vm.adBlocker ? "shield.lefthalf.filled" : "gearshape.fill").font(.system(size: 17, weight: .semibold))
                            .foregroundColor(vm.adBlocker ? .green : .white).frame(width: 44, height: 44).avGlassCircle()
                    }
                }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        switch vm.startSection {
                        case .favorites: favSection
                        case .bookmarks: bookmarksSection
                        case .readingList: readingSection
                        case .history: historySection
                        case .downloads: downloadsSection
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 110)
                }
            }
        }
    }

    private var favSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            if vm.showWhatsNew {
                ZStack(alignment: .topTrailing) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("What's New in Browser").font(.title3.bold()).foregroundColor(.white).frame(maxWidth: .infinity)
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "circle.lefthalf.filled").font(.title2).foregroundColor(.blue).frame(width: 38, height: 38).background(Circle().fill(Color.blue.opacity(0.25)))
                            VStack(alignment: .leading, spacing: 4) {
                                HStack { Text("Adaptive Dark Mode").font(.headline).foregroundColor(.white); Spacer(); Toggle("", isOn: $vm.adaptiveDark).labelsHidden().tint(.blue) }
                                Text("Automatically apply a dark appearance to light websites.").font(.subheadline).foregroundColor(Color.white.opacity(0.75))
                            }
                        }
                    }.padding(18).background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.ultraThinMaterial).overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.28))))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8))
                    Button { withAnimation { vm.showWhatsNew = false } } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Color.black.opacity(0.7), Color.white.opacity(0.75)) }.padding(12)
                }
            }
            HStack {
                Text(vm.isPrivateMode ? "Private Favorites" : "Favorites").font(.title2.bold()).foregroundColor(.white); Spacer()
                Button(action: onAddFav) { Image(systemName: "plus.circle.fill").font(.system(size: 18)).foregroundColor(Color.white.opacity(0.85)) }.padding(.trailing, 8)
                Button { withAnimation { vm.showAllFavorites.toggle() } } label: {
                    HStack(spacing: 4) { Text(vm.showAllFavorites ? "Show Less" : "Show More").font(.subheadline.bold()); Image(systemName: vm.showAllFavorites ? "chevron.down" : "chevron.right").font(.caption.bold()) }.foregroundColor(Color.white.opacity(0.92))
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 18) {
                ForEach(vm.showAllFavorites ? vm.favorites : Array(vm.favorites.prefix(8))) { item in
                    Button { onOpen(item.url) } label: {
                        VStack(spacing: 7) { AvengerFavTile(item: item); Text(item.title).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white).lineLimit(2).multilineTextAlignment(.center).frame(height: 32, alignment: .top) }
                    }.contextMenu {
                        Button { onOpen(item.url) } label: { Label("Open", systemImage: "safari") }
                        Button(role: .destructive) { vm.favorites.removeAll { $0.id == item.id } } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            }
        }
    }

    private var bookmarksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("Bookmarks").font(.title2.bold()).foregroundColor(.white); Spacer(); Button(action: onAddFav) { Label("Add", systemImage: "plus").font(.subheadline.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avGlassCapsule() } }
            box {
                if vm.favorites.isEmpty { empty("No bookmarks yet.") }
                else { ForEach(vm.favorites) { item in
                    HStack(spacing: 12) { AvengerFavTile(item: item, size: 36); VStack(alignment: .leading) { Text(item.title).font(.subheadline.bold()).foregroundColor(.white); Text(item.url).font(.caption).foregroundColor(Color.white.opacity(0.65)).lineLimit(1) }; Spacer(); Button { vm.favorites.removeAll { $0.id == item.id } } label: { Image(systemName: "trash").foregroundColor(Color.white.opacity(0.6)) } }
                        .padding(.vertical, 6).contentShape(Rectangle()).onTapGesture { onOpen(item.url) }
                    if item.id != vm.favorites.last?.id { Divider().background(Color.white.opacity(0.15)) }
                } }
            }
        }
    }

    private var readingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reading List").font(.title2.bold()).foregroundColor(.white)
            box {
                if vm.readingList.isEmpty { empty("Save pages from the page menu.") }
                else { ForEach(vm.readingList) { item in
                    HStack(spacing: 12) { Image(systemName: "eyeglasses").foregroundColor(.white); VStack(alignment: .leading) { Text(item.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1); Text(item.url).font(.caption).foregroundColor(Color.white.opacity(0.65)).lineLimit(1) }; Spacer(); Button { vm.readingList.removeAll { $0.id == item.id } } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Color.white.opacity(0.55)) } }
                        .padding(.vertical, 6).contentShape(Rectangle()).onTapGesture { onOpen(item.url) }
                    if item.id != vm.readingList.last?.id { Divider().background(Color.white.opacity(0.15)) }
                } }
            }
        }
    }

    private var historySection: some View {
        let f = histSearch.isEmpty ? vm.history : vm.history.filter { $0.title.localizedCaseInsensitiveContains(histSearch) || $0.url.localizedCaseInsensitiveContains(histSearch) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack { Text("History").font(.title2.bold()).foregroundColor(.white); Spacer(); if !vm.history.isEmpty { Button("Clear") { vm.history.removeAll() }.font(.subheadline.bold()).foregroundColor(.red).padding(.horizontal, 12).padding(.vertical, 6).avGlassCapsule() } }
            HStack { Image(systemName: "magnifyingglass").foregroundColor(Color.white.opacity(0.7)); TextField("Search History", text: $histSearch).foregroundColor(.white) }.padding(.horizontal, 14).padding(.vertical, 10).avGlassCapsule(darkTint: true)
            box {
                if f.isEmpty { empty("No history entries.") }
                else { ForEach(f) { item in
                    HStack(spacing: 12) { Image(systemName: "clock").foregroundColor(Color.white.opacity(0.75)); VStack(alignment: .leading) { Text(item.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1); Text("\(item.url) • \(item.date.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundColor(Color.white.opacity(0.65)).lineLimit(1) }; Spacer() }
                        .padding(.vertical, 6).contentShape(Rectangle()).onTapGesture { onOpen(item.url) }
                    if item.id != f.last?.id { Divider().background(Color.white.opacity(0.15)) }
                } }
            }
        }
    }

    private var downloadsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Downloads").font(.title2.bold()).foregroundColor(.white)
            box {
                if dl.items.isEmpty { empty("No downloaded videos yet.") }
                else { ForEach(dl.items) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { VStack(alignment: .leading) { Text(item.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1); Text("\(item.qualityLabel) • \(item.totalBytes > 0 ? avengerFmtBytes(item.totalBytes) : item.status.rawValue.capitalized)").font(.caption).foregroundColor(Color.white.opacity(0.7)) }; Spacer(); Button { dl.delete(item) } label: { Image(systemName: "trash").foregroundColor(Color.white.opacity(0.65)) } }
                        if [.downloading, .merging, .converting].contains(item.status) {
                            ProgressView(value: item.progress).tint(item.status == .converting ? .green : .blue)
                            HStack { Text(item.statusNote ?? "\(Int(item.progress * 100))% • \(avengerFmtSpeed(item.speedBytesPerSec))").font(.caption2).foregroundColor(Color.white.opacity(0.8)); Spacer(); if item.status == .downloading { Button("Pause") { dl.pause(item.id) }.font(.caption2.bold()).foregroundColor(.orange) } }
                        } else if [.paused, .waitingForNetwork, .failed].contains(item.status) {
                            HStack(spacing: 10) {
                                Button { dl.resume(item.id) } label: { Label("Resume", systemImage: "play.fill").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(Color.blue)) }
                                if !item.refererURL.isEmpty { Button { onOpen(item.refererURL) } label: { Label("Refresh Link", systemImage: "arrow.clockwise").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avGlassCapsule() } }
                            }
                        } else if item.status == .completed {
                            HStack(spacing: 10) {
                                Button { onPlay(dl.fileURL(for: item)) } label: { Label("Play", systemImage: "play.fill").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(Color.blue)) }
                                Button { onExport(dl.fileURL(for: item)) } label: { Label("Save to Files", systemImage: "folder.badge.plus").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avGlassCapsule() }
                            }
                        }
                    }.padding(.vertical, 6)
                    if item.id != dl.items.last?.id { Divider().background(Color.white.opacity(0.15)) }
                } }
            }
        }
    }

    private func box<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { c() }.padding(16)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.ultraThinMaterial).overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.28))))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
    }
    private func empty(_ s: String) -> some View { Text(s).font(.subheadline).foregroundColor(Color.white.opacity(0.7)).frame(maxWidth: .infinity).padding(.vertical, 20) }
}

private struct AvengerTabSwitcher: View {
    @ObservedObject var vm: AvengerBrowserStore
    @Binding var isPresented: Bool
    var onDownloads: () -> Void, onSettings: () -> Void
    @State private var searching = false 
    @State private var q = ""
    private var tabs: [AvengerTab] { q.isEmpty ? vm.currentTabs : vm.currentTabs.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.urlString.localizedCaseInsensitiveContains(q) } }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(avengerHex: "#2D3642"), Color(avengerHex: "#181E25")], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if searching {
                        HStack { Image(systemName: "magnifyingglass").foregroundColor(Color.white.opacity(0.75)); TextField("Search Tabs", text: $q).foregroundColor(.white); Button { withAnimation { q = ""; searching = false } } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Color.white.opacity(0.7)) } }.padding(.horizontal, 14).frame(height: 46).avGlassCapsule()
                    } else {
                        Button { withAnimation { searching = true } } label: { Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .semibold)).foregroundColor(.white).frame(width: 46, height: 46).avGlassCircle() }; Spacer()
                    }
                    Menu {
                        Button { vm.newTab(); withAnimation { isPresented = false } } label: { Label("New Tab", systemImage: "plus") }
                        Button { withAnimation { isPresented = false }; onDownloads() } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                        Button { withAnimation { isPresented = false }; onSettings() } label: { Label("Settings (Ad & Pop-Up Blocker)", systemImage: "gearshape") }
                        Divider()
                        Toggle(isOn: $vm.adBlocker) { Label("Ad Blocker", systemImage: "shield.lefthalf.filled") }
                        Toggle(isOn: $vm.popUpBlocker) { Label("Pop-Up Blocker", systemImage: "hand.raised.fill") }
                        Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode", systemImage: "iphone") }
                        Toggle(isOn: $vm.adaptiveDark) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
                        Divider()
                        Button(role: .destructive) { vm.closeAll() } label: { Label("Close All Tabs", systemImage: "xmark.square") }
                    } label: { Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold)).foregroundColor(.white).frame(width: 46, height: 46).avGlassCircle() }
                }.padding(.horizontal, 18).padding(.top, 12)

                ScrollView(showsIndicators: false) {
                    if tabs.count == 1, let single = tabs.first { tabCard(single, single: true).padding(.top, 26).padding(.horizontal, 54) }
                    else { LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 22) { ForEach(tabs) { tabCard($0, single: false) } }.padding(.top, 22).padding(.horizontal, 18) }
                }.padding(.bottom, 16)

                HStack(spacing: 12) {
                    Button { vm.newTab(); withAnimation { isPresented = false } } label: { Image(systemName: "plus").font(.system(size: 22, weight: .semibold)).foregroundColor(.white).frame(width: 50, height: 50).avGlassCircle() }
                    HStack(spacing: 0) {
                        Button { withAnimation { vm.isPrivateMode = true } } label: { Text("Private").font(.system(size: 16, weight: .semibold)).foregroundColor(vm.isPrivateMode ? Color.white : Color.white.opacity(0.55)).frame(maxWidth: .infinity).frame(height: 42).background(Capsule().fill(vm.isPrivateMode ? Color.white.opacity(0.22) : Color.clear)) }
                        Button { withAnimation { vm.isPrivateMode = false } } label: { Text(vm.normalTabs.count == 1 ? "Start Page" : "\(vm.normalTabs.count) Tabs").font(.system(size: 16, weight: .semibold)).foregroundColor(!vm.isPrivateMode ? Color.white : Color.white.opacity(0.55)).frame(maxWidth: .infinity).frame(height: 42).background(Capsule().fill(!vm.isPrivateMode ? Color.white.opacity(0.22) : Color.clear)) }
                    }.padding(4).avGlassCapsule(darkTint: true)
                    Button { withAnimation { isPresented = false } } label: { Image(systemName: "checkmark").font(.system(size: 20, weight: .bold)).foregroundColor(.white).frame(width: 50, height: 50).background(Circle().fill(Color.blue)) }
                }.padding(.horizontal, 18).padding(.bottom, 16)
            }
        }
    }

    private func tabCard(_ t: AvengerTab, single: Bool) -> some View {
        let sel = t.id == vm.activeTab.id
        return VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if t.isStartPage {
                        ZStack { AvengerWallpaper(priv: t.isPrivate); VStack(alignment: .leading, spacing: 8) { Text("Favorites").font(.system(size: single ? 13 : 9, weight: .bold)).foregroundColor(.white); LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) { ForEach(vm.favorites.prefix(8)) { AvengerFavTile(item: $0, size: single ? 46 : 28) } }; Spacer(minLength: 0) }.padding(single ? 14 : 10) }
                    } else if let s = t.snapshot { Image(uiImage: s).resizable().scaledToFill() }
                    else { ZStack { Color(avengerHex: "#1C2128"); Image(systemName: "globe").font(.title).foregroundColor(Color.white.opacity(0.5)) } }
                }.frame(height: single ? 360 : 210).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(sel ? Color.white.opacity(0.65) : Color.white.opacity(0.18), lineWidth: sel ? 2 : 1))
                Button { vm.close(t) } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Color.white, Color.black.opacity(0.55)) }.padding(10)
            }.onTapGesture { vm.select(t); withAnimation { isPresented = false } }
            HStack(spacing: 6) { Image(systemName: t.isStartPage ? "square.grid.3x3.fill" : "globe").font(.caption).foregroundColor(Color.white.opacity(0.85)); Text(t.isStartPage ? "Start Page" : t.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1) }
        }
    }
}

// MARK: - Main ContentView

struct ContentView: View {
    @StateObject private var vm = AvengerBrowserStore()
    @StateObject private var kb = AvengerKeyboardObserver()
    @StateObject private var dl = AvengerDownloadManager()

    @State private var addr = ""
    @State private var focused = false
    @State private var showTabs = false
    @State private var showAddFav = false
    @State private var showShare = false
    @State private var showDownloads = false
    @State private var showSettings = false
    @State private var expFile: AvengerExportURL?
    @State private var playFile: AvengerExportURL?

    private var downloadCompleteBinding: Binding<Bool> {
        Binding(
            get: { dl.promptSaveItem != nil },
            set: { if !$0 { dl.promptSaveItem = nil } }
        )
    }


    private var compactPill: Bool { !vm.activeTab.isStartPage && !focused && (kb.isVisible || vm.activeTab.isScrolledCompact) }

    var body: some View {
        ZStack {
            Group {
                if vm.activeTab.isStartPage {
                    AvengerStartPage(vm: vm, dl: dl, onOpen: { openURL($0) }, onAddFav: { showAddFav = true }, onSettings: { showSettings = true }, onExport: { expFile = AvengerExportURL(url: $0) }, onPlay: { playFile = AvengerExportURL(url: $0) })
                } else {
                    ZStack(alignment: .top) {
                        AvengerWebViewBox(webView: vm.activeTab.webView)
                            .ignoresSafeArea(vm.activeTab.isInWebFullscreen ? .all : .keyboard, edges: vm.activeTab.isInWebFullscreen ? .all : .bottom)
                        if vm.activeTab.isLoading && !vm.activeTab.isInWebFullscreen { ProgressView(value: vm.activeTab.estimatedProgress).progressViewStyle(.linear).tint(.blue) }
                    }
                }
            }

            if let toast = vm.toastMsg, !vm.activeTab.isInWebFullscreen, !showTabs {
                VStack {
                    HStack(spacing: 6) { Image(systemName: "hand.raised.fill").font(.caption.bold()).foregroundColor(.green); Text(toast).font(.caption.bold()).foregroundColor(.white) }
                        .padding(.horizontal, 14).padding(.vertical, 7).avGlassCapsule(darkTint: true).padding(.top, 10)
                    Spacer()
                }.transition(.move(edge: .top).combined(with: .opacity)).allowsHitTesting(false)
            }

            if !showTabs && !vm.activeTab.isInWebFullscreen {
                VStack {
                    Spacer()
                    if compactPill {
                        Button {
                            vm.activeTab.isScrolledCompact = false; addr = vm.activeTab.urlString
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { focused = true }
                        } label: {
                            Text(vm.activeTab.displayHost.isEmpty ? "Search" : vm.activeTab.displayHost).font(.system(size: 14, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                                .padding(.horizontal, 18).frame(height: 36).avGlassCapsule(darkTint: true)
                        }.buttonStyle(.plain).transition(.scale(scale: 0.78).combined(with: .opacity)).padding(.bottom, 10)
                    } else {
                        bottomBar.transition(.move(edge: .bottom).combined(with: .opacity)).padding(.horizontal, 14).padding(.bottom, 8)
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: compactPill)
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: focused)
            }

            if showTabs {
                AvengerTabSwitcher(vm: vm, isPresented: $showTabs, onDownloads: { showDownloads = true }, onSettings: { showSettings = true })
                    .transition(.opacity.combined(with: .scale(scale: 0.96))).zIndex(10)
            }
        }
        .statusBarHidden(vm.activeTab.isInWebFullscreen)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings) { AvengerSettingsSheet(vm: vm) }
        .sheet(isPresented: $showAddFav) { AvengerAddFavSheet(title: vm.activeTab.isStartPage ? "" : vm.activeTab.title, url: vm.activeTab.isStartPage ? "" : vm.activeTab.urlString) { vm.addFav($0, $1) } }
        .sheet(isPresented: $showShare) { if let u = URL(string: vm.activeTab.urlString) { AvengerShareSheet(items: [u]) } }
        .sheet(isPresented: $vm.showVideoPicker) { AvengerVideoPickerSheet(tab: vm.activeTab, dl: dl, onOpenDownloads: { showDownloads = true }) }
        .sheet(isPresented: $showDownloads) { AvengerDownloadsSheet(dl: dl, onOpenSource: { openURL($0) }) }
        .sheet(item: $expFile) { AvengerFileExportPicker(url: $0.url) }
        .sheet(item: $playFile) { AvengerPlayerSheet(url: $0.url) }
        .alert("Download Complete", isPresented: downloadCompleteBinding) {
            if let item = dl.promptSaveItem {
                Button("Save to Files") { let u = dl.fileURL(for: item); dl.promptSaveItem = nil; showDownloads = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { expFile = AvengerExportURL(url: u) } }
                Button("Play Video") { let u = dl.fileURL(for: item); dl.promptSaveItem = nil; showDownloads = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { playFile = AvengerExportURL(url: u) } }
                Button("Open Downloads") { dl.promptSaveItem = nil; showDownloads = true }
                Button("Later", role: .cancel) { dl.promptSaveItem = nil }
            }
        } message: {
            if let item = dl.promptSaveItem { Text("\"\(item.title)\" (\(item.qualityLabel)) finished downloading. Save it to Files?") }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if !focused {
                Button { vm.activeTab.goBackOrHome() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold))
                        .foregroundColor(vm.activeTab.isStartPage ? Color.white.opacity(0.35) : Color.white)
                        .frame(width: 48, height: 48).avGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }.disabled(vm.activeTab.isStartPage)
            }
            HStack(spacing: 8) {
                if focused {
                    Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundColor(Color.white.opacity(0.75))
                    AvengerAddressField(text: $addr, isFocused: $focused, onCommit: submit).frame(height: 36)
                } else if vm.activeTab.isStartPage {
                    Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundColor(Color.white.opacity(0.85))
                    Text("Search or enter website name").font(.system(size: 16)).foregroundColor(Color.white.opacity(0.65)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    pageMenu
                    Text(vm.activeTab.displayHost.isEmpty ? vm.activeTab.urlString : vm.activeTab.displayHost).font(.system(size: 15.5, weight: .medium)).foregroundColor(.white).lineLimit(1).frame(maxWidth: .infinity)
                    Button { if vm.activeTab.isLoading { vm.activeTab.webView.stopLoading() } else { vm.activeTab.webView.reload() } } label: {
                        Image(systemName: vm.activeTab.isLoading ? "xmark" : "arrow.clockwise").font(.system(size: 14, weight: .semibold)).foregroundColor(Color.white.opacity(0.9)).frame(width: 28, height: 28)
                    }
                }
            }
            .padding(.horizontal, 14).frame(height: 48).avGlassCapsule(darkTint: !vm.activeTab.isStartPage || focused)
            .contentShape(Capsule()).onTapGesture { if !focused { addr = vm.activeTab.isStartPage ? "" : vm.activeTab.urlString; focused = true } }

            if focused {
                Button { focused = false } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundColor(.white).frame(width: 48, height: 48).avGlassCircle(darkTint: true) }
            } else {
                Button { vm.activeTab.captureSnapshot(); withAnimation { showTabs = true } } label: {
                    ZStack {
                        Image(systemName: "square.on.square").font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                        if vm.currentTabs.count > 1 { Text("\(vm.currentTabs.count)").font(.system(size: 9, weight: .bold)).foregroundColor(.white).offset(x: 2, y: 2) }
                    }.frame(width: 48, height: 48).avGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }
            }
        }
    }

    private var pageMenu: some View {
        Menu {
            Section(vm.isMobileMode ? "Mode: Mobile" : "Mode: Desktop PC (Default)") { Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode", systemImage: "iphone") } }
            Section("Protection") {
                Toggle(isOn: $vm.adBlocker) { Label("Ad Blocker", systemImage: "shield.lefthalf.filled") }
                Toggle(isOn: $vm.popUpBlocker) { Label("Pop-Up Blocker", systemImage: "hand.raised.fill") }
                Button { showSettings = true } label: { Label("Browser Settings", systemImage: "gearshape") }
            }
            Section("Video") {
                Button { vm.activeTab.enterFullscreen() } label: { Label("Full-Screen Active Video", systemImage: "arrow.up.left.and.arrow.down.right") }
                Button { showDownloads = true } label: { Label(dl.activeCount > 0 ? "Downloads (\(dl.activeCount) active)" : "Downloads", systemImage: "folder.fill") }
            }
            Divider()
            Button { vm.activeTab.goHome(); vm.startSection = .favorites } label: { Label("Start Page / Home", systemImage: "house") }
            if vm.activeTab.canGoForward { Button { vm.activeTab.webView.goForward() } label: { Label("Forward", systemImage: "chevron.right") } }
            Button { showAddFav = true } label: { Label("Add to Favorites", systemImage: "star") }
            Button { vm.addRead(vm.activeTab.title, vm.activeTab.urlString) } label: { Label("Add to Reading List", systemImage: "eyeglasses") }
            Button { vm.activeTab.goHome(); vm.startSection = .history } label: { Label("History", systemImage: "clock") }
            Divider()
            Toggle(isOn: $vm.adaptiveDark) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
            Button { showShare = true } label: { Label("Share", systemImage: "square.and.arrow.up") }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: vm.isMobileMode ? "iphone" : "desktopcomputer").font(.system(size: 16, weight: .medium)).foregroundColor(Color.white.opacity(0.9)).frame(width: 28, height: 28)
                if dl.activeCount > 0 { Circle().fill(Color.blue).frame(width: 7, height: 7).offset(x: 1, y: 2) }
                else if vm.adBlocker { Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: 1, y: 2) }
            }
        }
    }

    private func openURL(_ u: String) { focused = false; vm.activeTab.loadInput(u) }
    private func submit() { let q = addr.trimmingCharacters(in: .whitespacesAndNewlines); focused = false; if !q.isEmpty { vm.activeTab.loadInput(q) } }
}
