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

        function defineGetter(obj, prop, val) {
            try {
                Object.defineProperty(obj, prop, {
                    get: function() { return val; },
                    configurable: true
                });
            } catch (e) {}
        }

        defineGetter(Navigator.prototype, 'userAgent', desktopUA);
        defineGetter(Navigator.prototype, 'appVersion', desktopAppVersion);
        defineGetter(Navigator.prototype, 'platform', 'Win32');
        defineGetter(Navigator.prototype, 'vendor', 'Google Inc.');
        defineGetter(Navigator.prototype, 'maxTouchPoints', 0);
        defineGetter(Navigator.prototype, 'hardwareConcurrency', 8);
        defineGetter(Navigator.prototype, 'deviceMemory', 8);
        defineGetter(Navigator.prototype, 'oscpu', 'Windows NT 10.0; Win64; x64');

        var uaData = {
            brands: [
                { brand: 'Google Chrome', version: '131' },
                { brand: 'Chromium', version: '131' },
                { brand: 'Not_A Brand', version: '24' }
            ],
            mobile: false,
            platform: 'Windows',
            getHighEntropyValues: function(hints) {
                return Promise.resolve({
                    architecture: 'x86',
                    bitness: '64',
                    brands: this.brands,
                    fullVersionList: [
                        { brand: 'Google Chrome', version: '131.0.6778.205' },
                        { brand: 'Chromium', version: '131.0.6778.205' },
                        { brand: 'Not_A Brand', version: '24.0.0.0' }
                    ],
                    mobile: false,
                    model: '',
                    platform: 'Windows',
                    platformVersion: '15.0.0',
                    uaFullVersion: '131.0.6778.205'
                });
            },
            toJSON: function() {
                return { brands: this.brands, mobile: false, platform: 'Windows' };
            }
        };
        defineGetter(Navigator.prototype, 'userAgentData', uaData);

        try {
            if (!window.chrome) {
                Object.defineProperty(window, 'chrome', {
                    value: { runtime: {} },
                    configurable: true
                });
            }
        } catch (e) {}

        defineGetter(Screen.prototype, 'width', 1920);
        defineGetter(Screen.prototype, 'height', 1080);
        defineGetter(Screen.prototype, 'availWidth', 1920);
        defineGetter(Screen.prototype, 'availHeight', 1040);
        defineGetter(Screen.prototype, 'colorDepth', 24);
        defineGetter(Screen.prototype, 'pixelDepth', 24);
        defineGetter(window, 'outerWidth', 1920);
        defineGetter(window, 'outerHeight', 1080);
        defineGetter(window, 'orientation', undefined);

        try {
            var origMatchMedia = window.matchMedia.bind(window);
            window.matchMedia = function(query) {
                var q = String(query || '').toLowerCase().replace(/\s+/g, '');
                var forced = null;
                if (q.indexOf('pointer:coarse') !== -1 || q.indexOf('any-pointer:coarse') !== -1 || q.indexOf('hover:none') !== -1 || q.indexOf('any-hover:none') !== -1) {
                    forced = false;
                } else if (q.indexOf('pointer:fine') !== -1 || q.indexOf('any-pointer:fine') !== -1 || q.indexOf('hover:hover') !== -1 || q.indexOf('any-hover:hover') !== -1) {
                    forced = true;
                }
                var mql = origMatchMedia(query);
                if (forced === null) return mql;
                return {
                    matches: forced,
                    media: query,
                    onchange: null,
                    addListener: function() {},
                    removeListener: function() {},
                    addEventListener: function() {},
                    removeEventListener: function() {},
                    dispatchEvent: function() { return false; }
                };
            };
        } catch (e) {}

        function enforceDesktopViewport() {
            try {
                var head = document.head || document.documentElement;
                if (!head) return;
                var meta = document.querySelector('meta[name="viewport"]');
                var desktopContent = 'width=1280, initial-scale=0.31, minimum-scale=0.1, maximum-scale=5.0, user-scalable=yes';
                if (!meta) {
                    meta = document.createElement('meta');
                    meta.name = 'viewport';
                    meta.content = desktopContent;
                    head.appendChild(meta);
                } else if (meta.content !== desktopContent) {
                    meta.setAttribute('content', desktopContent);
                }
            } catch (e) {}
        }

        enforceDesktopViewport();
        document.addEventListener('DOMContentLoaded', enforceDesktopViewport, { once: true });
        try {
            var observer = new MutationObserver(function() { enforceDesktopViewport(); });
            observer.observe(document.documentElement || document, { childList: true, subtree: true });
            setTimeout(function() { observer.disconnect(); }, 6000);
        } catch (e) {}
    })();
    """#
}

// MARK: - Video Sniffer + Floating Above-Video Download & Refresh Buttons

private enum AvengerVideoSniffer {
    static let networkHookJS = #"""
    (function() {
        if (window.__avengerVideoSnifferReady) return;
        window.__avengerVideoSnifferReady = true;

        var seen = new Set();
        window.__avengerClearSeen = function() {
            seen.clear();
        };

        var adKeywords = [
            'doubleclick', 'googlesyndication', 'googleadservices', 'adservice',
            'exoclick', 'exosrv', 'realsrv', 'juicyads', 'trafficjunky', 'trafficfactory',
            'popads', 'popcash', 'adsterra', 'hilltopads', 'vast', 'vpaid',
            'preroll', 'pre-roll', 'midroll', 'adserver', 'adclick', 'syndication',
            '/ads/', '_ad.', '-ad.', 'sponsor', 'promo_video', 'commercial'
        ];

        function isLikelyAdUrl(url, duration) {
            var lower = String(url || '').toLowerCase();
            for (var i = 0; i < adKeywords.length; i++) {
                if (lower.indexOf(adKeywords[i]) !== -1) return true;
            }
            if (duration && duration > 0 && duration < 22) return true;
            return false;
        }

        function postMsg(payload) {
            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.avengerVideo) {
                    window.webkit.messageHandlers.avengerVideo.postMessage(payload);
                }
            } catch (e) {}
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
                type: 'stream',
                url: url,
                quality: quality || 'Direct Video',
                format: format || 'MP4',
                title: title || document.title || 'Video',
                referer: window.location.href,
                size: size || 0,
                duration: dur,
                isAd: isLikelyAdUrl(url, dur)
            });
        }

        function classifyUrl(rawUrl) {
            if (!rawUrl || typeof rawUrl !== 'string') return null;
            if (rawUrl.indexOf('blob:') === 0 || rawUrl.indexOf('data:') === 0) return null;
            var abs = resolveAbs(rawUrl);
            var lower = abs.toLowerCase();
            if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('format=m3u8') !== -1) {
                return { url: abs, format: 'HLS', quality: 'Auto (HLS)' };
            }
            if (lower.indexOf('.mp4') !== -1 || lower.indexOf('mime=video%2fmp4') !== -1 || lower.indexOf('mime=video/mp4') !== -1) {
                return { url: abs, format: 'MP4', quality: guessQuality(lower) };
            }
            if (lower.indexOf('.webm') !== -1 || lower.indexOf('mime=video%2fwebm') !== -1) {
                return { url: abs, format: 'WEBM', quality: guessQuality(lower) };
            }
            if (lower.indexOf('.mov') !== -1 || lower.indexOf('.m4v') !== -1) {
                return { url: abs, format: 'MP4', quality: guessQuality(lower) };
            }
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
                if (data.streamingData.hlsManifestUrl) {
                    reportStream(data.streamingData.hlsManifestUrl, 'Auto (HLS)', 'HLS', title, 0, dur);
                }
                var formats = data.streamingData.formats || [];
                formats.forEach(function(f) {
                    if (f && f.url) {
                        var label = f.qualityLabel || (f.height ? (f.height + 'p') : 'MP4');
                        var size = f.contentLength ? parseInt(f.contentLength, 10) : 0;
                        reportStream(f.url, label + ' (Audio+Video)', 'MP4', title, size, dur);
                    }
                });
                var adaptive = data.streamingData.adaptiveFormats || [];
                adaptive.forEach(function(f) {
                    if (f && f.url && f.mimeType && f.mimeType.indexOf('video/mp4') !== -1) {
                        var label = f.qualityLabel || (f.height ? (f.height + 'p') : 'HD Video');
                        var size = f.contentLength ? parseInt(f.contentLength, 10) : 0;
                        reportStream(f.url, label + ' (Video)', 'MP4', title, size, dur);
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
                        if (ct.indexOf('mpegurl') !== -1 || rUrl.toLowerCase().indexOf('.m3u8') !== -1) {
                            reportStream(rUrl, 'Auto (HLS)', 'HLS', document.title, 0, 0);
                        } else if (ct.indexOf('video/') !== -1) {
                            reportStream(rUrl, guessQuality(rUrl.toLowerCase()), ct.indexOf('webm') !== -1 ? 'WEBM' : 'MP4', document.title, 0, 0);
                        } else if (rUrl.indexOf('/youtubei/v1/player') !== -1) {
                            resp.clone().json().then(inspectYouTubeData).catch(function() {});
                        }
                    } catch (e) {}
                    return resp;
                });
            };
        }

        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
            this.__avengerUrl = url;
            try {
                var match = classifyUrl(url);
                if (match) reportStream(match.url, match.quality, match.format, document.title, 0, 0);
            } catch (e) {}
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function() {
            this.addEventListener('load', function() {
                try {
                    var url = this.responseURL || this.__avengerUrl || '';
                    var ct = (this.getResponseHeader('content-type') || '').toLowerCase();
                    if (ct.indexOf('mpegurl') !== -1) {
                        reportStream(url, 'Auto (HLS)', 'HLS', document.title, 0, 0);
                    } else if (ct.indexOf('video/') !== -1) {
                        reportStream(url, guessQuality(url.toLowerCase()), 'MP4', document.title, 0, 0);
                    } else if (url.indexOf('/youtubei/v1/player') !== -1 && this.responseText) {
                        inspectYouTubeData(JSON.parse(this.responseText));
                    }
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
        var refreshBtnId = '__avenger_floating_rf_btn';

        function scanDOM() {
            try {
                if (window.ytInitialPlayerResponse && window.__avengerInspectYT) {
                    window.__avengerInspectYT(window.ytInitialPlayerResponse);
                }
            } catch (e) {}

            // Scan performance resource entries too (catches recently loaded m3u8/mp4 after ad finishes)
            try {
                if (window.performance && window.performance.getEntriesByType) {
                    var entries = window.performance.getEntriesByType('resource');
                    var recent = entries.slice(-40);
                    recent.forEach(function(ent) {
                        if (ent && ent.name && window.__avengerClassifyUrl && window.__avengerReportStream) {
                            var m = window.__avengerClassifyUrl(ent.name);
                            if (m) window.__avengerReportStream(m.url, m.quality, m.format, document.title, 0, 0);
                        }
                    });
                }
            } catch (e) {}

            var videos = Array.from(document.querySelectorAll('video'));
            var primaryVideo = null;
            var maxArea = 0;

            videos.forEach(function(v) {
                try {
                    var dur = (v.duration && isFinite(v.duration)) ? v.duration : 0;
                    var sources = [];
                    if (v.currentSrc) sources.push({ src: v.currentSrc, label: v.videoHeight ? (v.videoHeight + 'p') : '' });
                    if (v.src) sources.push({ src: v.src, label: v.videoHeight ? (v.videoHeight + 'p') : '' });
                    v.querySelectorAll('source').forEach(function(s) {
                        if (s.src) {
                            var lbl = s.getAttribute('label') || s.getAttribute('size') || s.getAttribute('data-res') || s.getAttribute('title') || '';
                            sources.push({ src: s.src, label: lbl });
                        }
                    });
                    sources.forEach(function(item) {
                        if (item.src && item.src.indexOf('blob:') !== 0 && window.__avengerReportStream) {
                            var cls = window.__avengerClassifyUrl ? window.__avengerClassifyUrl(item.src) : null;
                            var fmt = cls ? cls.format : (item.src.toLowerCase().indexOf('.m3u8') !== -1 ? 'HLS' : 'MP4');
                            var q = item.label || (cls ? cls.quality : 'Direct Video');
                            window.__avengerReportStream(item.src, q, fmt, document.title, 0, dur);
                        }
                    });

                    var rect = v.getBoundingClientRect();
                    var area = rect.width * rect.height;
                    if (rect.width >= 140 && rect.height >= 90 && rect.bottom > 40 && rect.top < window.innerHeight - 40) {
                        if (area > maxArea) {
                            maxArea = area;
                            primaryVideo = v;
                        }
                    }
                } catch (e) {}
            });

            if (window.top === window) {
                updateFloatingControls(primaryVideo);
            }
        }

        window.__avengerResetAndRescan = function() {
            if (window.__avengerClearSeen) window.__avengerClearSeen();
            scanDOM();
        };

        function ensureControls() {
            var wrap = document.getElementById(wrapId);
            if (wrap) return wrap;

            wrap = document.createElement('div');
            wrap.id = wrapId;
            wrap.style.cssText = [
                'position:fixed',
                'z-index:2147483647',
                'display:none',
                'align-items:center',
                'gap:6px',
                'user-select:none'
            ].join(';');

            var dlBtn = document.createElement('button');
            dlBtn.type = 'button';
            dlBtn.innerHTML = '<span style="font-size:14px;font-weight:800;margin-right:5px;">&#8595;</span>Download';
            dlBtn.style.cssText = [
                'display:inline-flex',
                'align-items:center',
                'justify-content:center',
                'padding:6px 13px',
                'border-radius:999px',
                'border:1px solid rgba(255,255,255,0.45)',
                'background:rgba(15,23,42,0.82)',
                'backdrop-filter:blur(10px)',
                '-webkit-backdrop-filter:blur(10px)',
                'color:#ffffff',
                'font-family:-apple-system,BlinkMacSystemFont,sans-serif',
                'font-size:13px',
                'font-weight:700',
                'box-shadow:0 4px 16px rgba(0,0,0,0.45)',
                'cursor:pointer',
                '-webkit-tap-highlight-color:transparent'
            ].join(';');
            dlBtn.addEventListener('click', function(e) {
                e.preventDefault();
                e.stopPropagation();
                scanDOM();
                if (window.__avengerPostMsg) {
                    window.__avengerPostMsg({ type: 'openPicker', title: document.title || 'Video' });
                }
            }, true);

            var rfBtn = document.createElement('button');
            rfBtn.id = refreshBtnId;
            rfBtn.type = 'button';
            rfBtn.title = 'Refresh active video (skip ad)';
            rfBtn.innerHTML = '&#8635;';
            rfBtn.style.cssText = [
                'display:inline-flex',
                'align-items:center',
                'justify-content:center',
                'width:32px',
                'height:32px',
                'border-radius:999px',
                'border:1px solid rgba(255,255,255,0.45)',
                'background:rgba(15,23,42,0.82)',
                'backdrop-filter:blur(10px)',
                '-webkit-backdrop-filter:blur(10px)',
                'color:#ffffff',
                'font-family:-apple-system,BlinkMacSystemFont,sans-serif',
                'font-size:15px',
                'font-weight:700',
                'box-shadow:0 4px 16px rgba(0,0,0,0.45)',
                'cursor:pointer',
                '-webkit-tap-highlight-color:transparent'
            ].join(';');
            rfBtn.addEventListener('click', function(e) {
                e.preventDefault();
                e.stopPropagation();
                rfBtn.innerHTML = '&#10003;';
                if (window.__avengerPostMsg) {
                    window.__avengerPostMsg({ type: 'clearStreams' });
                }
                setTimeout(function() {
                    window.__avengerResetAndRescan();
                    setTimeout(function() { rfBtn.innerHTML = '&#8635;'; }, 650);
                }, 120);
            }, true);

            wrap.appendChild(dlBtn);
            wrap.appendChild(rfBtn);
            (document.body || document.documentElement).appendChild(wrap);
            return wrap;
        }

        function updateFloatingControls(video) {
            var wrap = ensureControls();
            if (!video) {
                wrap.style.display = 'none';
                return;
            }
            var rect = video.getBoundingClientRect();
            var topPos = Math.max(8, rect.top - 38);
            if (rect.top < 46) {
                topPos = Math.max(8, rect.top + 10);
            }
            var rightPos = Math.max(10, window.innerWidth - rect.right + 10);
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
        var existing = document.getElementById('avenger-adaptive-dark-style');
        if (existing) return;
        var bg = window.getComputedStyle(document.body || document.documentElement).backgroundColor;
        var isLight = true;
        if (bg && bg !== 'rgba(0, 0, 0, 0)' && bg !== 'transparent') {
            var match = bg.match(/\d+/g);
            if (match && match.length >= 3) {
                var lum = (0.299 * Number(match[0]) + 0.587 * Number(match[1]) + 0.114 * Number(match[2]));
                if (lum < 120) isLight = false;
            }
        }
        if (!isLight) return;
        var style = document.createElement('style');
        style.id = 'avenger-adaptive-dark-style';
        style.textContent = 'html { filter: invert(0.92) hue-rotate(180deg) !important; background: #121212 !important; } img, video, picture, canvas, iframe, [style*="background-image"] { filter: invert(1) hue-rotate(180deg) !important; }';
        (document.head || document.documentElement).appendChild(style);
    })();
    """#

    static let disableJS = #"""
    (function() {
        var existing = document.getElementById('avenger-adaptive-dark-style');
        if (existing) existing.remove();
    })();
    """#
}

// MARK: - Media Format Validation & MPEG-TS Cleaning Helpers

private enum AvengerDetectedContainer {
    case mp4
    case mpegTS
    case webm
    case invalidHTML
    case unknown
}

private enum AvengerMediaValidator {
    /// Checks first bytes of a file/buffer to identify genuine media vs HTML error pages
    static func inspect(data: Data) -> AvengerDetectedContainer {
        guard data.count >= 12 else { return .unknown }
        let bytes = [UInt8](data.prefix(512))

        // Check for HTML / XML / JSON error text masquerading as video
        if let ascii = String(bytes: bytes.prefix(128), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() {
            if ascii.hasPrefix("<!doctype") || ascii.hasPrefix("<html") ||
               ascii.hasPrefix("<?xml") || ascii.hasPrefix("{") ||
               ascii.contains("<title>") || ascii.contains("<head>") {
                return .invalidHTML
            }
        }

        // ISO BMFF / MP4 / M4V / MOV (`ftyp`, `moov`, `mdat`, `styp` at bytes 4..7)
        if bytes.count >= 8 {
            let box = String(bytes: bytes[4..<8], encoding: .ascii)
            if box == "ftyp" || box == "moov" || box == "mdat" || box == "styp" || box == "free" || box == "wide" {
                return .mp4
            }
        }

        // WebM / Matroska (`1A 45 DF A3`)
        if bytes[0] == 0x1A && bytes[1] == 0x45 && bytes[2] == 0xDF && bytes[3] == 0xA3 {
            return .webm
        }

        // MPEG-TS (`0x47` sync byte every 188 bytes)
        if findTSSyncOffset(in: bytes) != nil {
            return .mpegTS
        }

        return .unknown
    }

    static func inspectFile(at url: URL) -> AvengerDetectedContainer {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? fh.close() }
        let header = (try? fh.read(upToCount: 1024)) ?? Data()
        return inspect(data: header)
    }

    /// Finds offset of valid 188-byte MPEG-TS packet sync cadence (even if server prepended fake PNG/GIF bytes)
    static func findTSSyncOffset(in bytes: [UInt8]) -> Int? {
        if bytes.count >= 377 {
            let maxStart = min(256, bytes.count - 377)
            for i in 0...maxStart {
                if bytes[i] == 0x47 && bytes[i + 188] == 0x47 && bytes[i + 376] == 0x47 {
                    return i
                }
            }
        } else if bytes.count >= 189 {
            let maxStart = min(64, bytes.count - 189)
            for i in 0...maxStart {
                if bytes[i] == 0x47 && bytes[i + 188] == 0x47 {
                    return i
                }
            }
        } else if bytes.first == 0x47 {
            return 0
        }
        return nil
    }

    /// Strips fake image/garbage header bytes prepended before MPEG-TS sync byte by some movie hosts
    static func cleanSegmentData(_ data: Data) -> Data {
        guard data.count >= 377 else { return data }
        let head = [UInt8](data.prefix(640))
        // Keep fMP4 segments untouched
        if head.count >= 8 {
            let box = String(bytes: head[4..<8], encoding: .ascii)
            if box == "ftyp" || box == "styp" || box == "moof" || box == "sidx" {
                return data
            }
        }
        if let offset = findTSSyncOffset(in: head), offset > 0 {
            return data.subdata(in: offset..<data.count)
        }
        return data
    }

    static func isDisallowedContentType(_ mime: String?) -> Bool {
        guard let lower = mime?.lowercased(), !lower.isEmpty else { return false }
        return lower.contains("text/html") ||
               lower.contains("application/xhtml") ||
               lower.contains("application/json") ||
               lower.contains("text/javascript") ||
               lower.contains("application/javascript") ||
               lower.contains("text/css")
    }
}

// MARK: - Localhost HTTP HLS Server (Makes Downloaded .ts Videos Play Natively in AVPlayer!)

private final class AvengerLocalTSServer {
    private let queue = DispatchQueue(label: "avenger.local.ts.server")
    private var listener: NWListener?
    private var fileURL: URL?
    private var fileSize: Int64 = 0

    func start(for fileURL: URL) -> URL? {
        stop()
        self.fileURL = fileURL
        self.fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        guard fileSize > 0 else { return nil }

        guard let newListener = try? NWListener(using: .tcp, on: .any) else { return nil }
        self.listener = newListener

        let sem = DispatchSemaphore(value: 0)
        var readyPort: UInt16?

        newListener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                readyPort = newListener.port?.rawValue
                sem.signal()
            case .failed, .cancelled:
                sem.signal()
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }

        newListener.start(queue: queue)
        _ = sem.wait(timeout: .now() + 1.5)

        guard let port = readyPort else {
            stop()
            return nil
        }
        return URL(string: "http://127.0.0.1:\(port)/playlist.m3u8")
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    deinit {
        stop()
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
            guard let self = self, error == nil, let data = data,
                  let reqText = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }

            let lines = reqText.components(separatedBy: "\r\n")
            let firstLine = lines.first ?? ""
            let parts = firstLine.split(separator: " ")
            let path = parts.count >= 2 ? String(parts[1]) : "/"

            if path.contains("playlist.m3u8") {
                self.sendPlaylist(on: conn)
            } else if path.contains("stream.ts") {
                let rangeHeader = lines.first(where: { $0.lowercased().hasPrefix("range:") })
                self.sendVideoFile(on: conn, rangeHeader: rangeHeader)
            } else {
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    private func sendPlaylist(on conn: NWConnection) {
        let m3u8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:14400
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:14400.0,
        stream.ts
        #EXT-X-ENDLIST
        """
        let body = Data(m3u8.utf8)
        let headers = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(headers.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func sendVideoFile(on conn: NWConnection, rangeHeader: String?) {
        guard let url = fileURL, let handle = try? FileHandle(forReadingFrom: url) else {
            conn.cancel()
            return
        }

        var startOffset: Int64 = 0
        var endOffset: Int64 = max(0, fileSize - 1)
        var isPartial = false

        if let rangeHeader = rangeHeader,
           let eqIdx = rangeHeader.firstIndex(of: "=") {
            let spec = rangeHeader[rangeHeader.index(after: eqIdx)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 2 {
                if let s = Int64(bounds[0]) {
                    startOffset = min(s, max(0, fileSize - 1))
                    isPartial = true
                }
                if let e = Int64(bounds[1]) {
                    endOffset = min(e, max(0, fileSize - 1))
                }
            }
        }

        let length = max(0, endOffset - startOffset + 1)
        let headerStr: String
        if isPartial {
            headerStr = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(startOffset)-\(endOffset)/\(fileSize)\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n"
        } else {
            headerStr = "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n"
        }

        do {
            try handle.seek(toOffset: UInt64(startOffset))
        } catch {
            try? handle.close()
            conn.cancel()
            return
        }

        conn.send(content: Data(headerStr.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                conn.cancel()
                return
            }
            self?.streamChunk(handle: handle, remaining: length, on: conn)
        })
    }

    private func streamChunk(handle: FileHandle, remaining: Int64, on conn: NWConnection) {
        if remaining <= 0 {
            try? handle.close()
            conn.cancel()
            return
        }
        let chunkSize = Int(min(remaining, 262_144)) // 256 KB streaming chunks
        guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
            try? handle.close()
            conn.cancel()
            return
        }
        let nextRemaining = remaining - Int64(chunk.count)
        conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil || nextRemaining <= 0 {
                try? handle.close()
                conn.cancel()
            } else {
                self?.streamChunk(handle: handle, remaining: nextRemaining, on: conn)
            }
        })
    }
}

// MARK: - Download Error Classification

private enum AvengerDownloadError: LocalizedError {
    case httpStatus(Int)
    case invalidMediaResponse(String)
    case invalidPlaylist(String)
    case encryptedStream
    case noSegments

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            if code == 410 {
                return "Server returned HTTP 410 (Video link expired or blocked). Tap Refresh Link to grab a new link."
            } else if code == 403 {
                return "Server returned HTTP 403 (Access blocked). Tap Refresh Link or Resume."
            }
            return "Server returned HTTP \(code)"
        case .invalidMediaResponse(let msg):
            return msg
        case .invalidPlaylist(let msg):
            return msg
        case .encryptedStream:
            return "This stream is DRM/AES encrypted and cannot be downloaded directly."
        case .noSegments:
            return "No downloadable video segments found in this stream."
        }
    }

    var isServerBlockOrExpired: Bool {
        switch self {
        case .httpStatus(let code):
            return code == 403 || code == 410 || code == 429 || code == 503 || code == 401
        case .invalidMediaResponse:
            return true
        default:
            return false
        }
    }
}

private func avengerIsRecoverableNetworkError(_ error: Error) -> Bool {
    let nsErr = error as NSError
    if nsErr.domain == NSURLErrorDomain {
        switch nsErr.code {
        case NSURLErrorNotConnectedToInternet,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorTimedOut,
             NSURLErrorCannotConnectToHost,
             NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorDataNotAllowed,
             NSURLErrorInternationalRoamingOff,
             NSURLErrorCallIsActive,
             NSURLErrorSecureConnectionFailed:
            return true
        default:
            return false
        }
    }
    return false
}

// MARK: - Anti-Block Bypass Header Profiles

private struct AvengerBypassProfile {
    let name: String
    let userAgent: String
    let refererMode: RefererMode
    let includeOrigin: Bool
    let includeSecFetch: Bool
    let includeCookies: Bool

    enum RefererMode {
        case fullPage
        case rootDomain
        case none
    }

    static func profiles(primaryUA: String) -> [AvengerBypassProfile] {
        [
            AvengerBypassProfile(
                name: "Browser Direct",
                userAgent: primaryUA,
                refererMode: .fullPage,
                includeOrigin: true,
                includeSecFetch: true,
                includeCookies: true
            ),
            AvengerBypassProfile(
                name: "Origin Bypass",
                userAgent: primaryUA,
                refererMode: .rootDomain,
                includeOrigin: false,
                includeSecFetch: false,
                includeCookies: true
            ),
            AvengerBypassProfile(
                name: "Mobile UA Bypass",
                userAgent: AvengerDesktopSpoof.mobileSafariUserAgent,
                refererMode: .rootDomain,
                includeOrigin: false,
                includeSecFetch: false,
                includeCookies: true
            ),
            AvengerBypassProfile(
                name: "Clean Direct Bypass",
                userAgent: AvengerDesktopSpoof.desktopPCUserAgent,
                refererMode: .none,
                includeOrigin: false,
                includeSecFetch: false,
                includeCookies: false
            )
        ]
    }
}

// MARK: - Persistent Resumable Streaming Downloader (Validates Real Video + Byte-Exact Resume)

private final class AvengerStreamingDownloader: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var partialFileURL: URL?
    private var fileHandle: FileHandle?
    private var existingOffset: Int64 = 0
    private var writtenBytes: Int64 = 0
    private var totalExpected: Int64 = 0
    private var customError: Error?
    private var validatedInitialBytes = false
    private var lastUpdateTime = Date()
    private var lastReportedBytes: Int64 = 0
    private var didFinish = false

    private var onProgress: ((Int64, Int64, Double) -> Void)?
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?

    func stream(request baseRequest: URLRequest,
                to partialURL: URL,
                onProgress: @escaping (Int64, Int64, Double) -> Void) async throws {
        self.partialFileURL = partialURL
        self.onProgress = onProgress
        self.didFinish = false
        self.customError = nil

        let currentSize = (try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? Int64) ?? 0
        self.existingOffset = currentSize
        self.writtenBytes = currentSize
        self.lastReportedBytes = currentSize
        self.validatedInitialBytes = currentSize > 0
        self.lastUpdateTime = Date()

        var request = baseRequest
        if currentSize > 0 {
            request.setValue("bytes=\(currentSize)-", forHTTPHeaderField: "Range")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 3600
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4

        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = urlSession

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.lock.lock()
                self.continuation = cont
                self.lock.unlock()

                let task = urlSession.dataTask(with: request)
                task.resume()
            }
        } onCancel: {
            urlSession.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.allow)
            return
        }

        let status = http.statusCode

        // Reject HTML / JSON / script block pages pretending to be HTTP 200 video!
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType
        if AvengerMediaValidator.isDisallowedContentType(contentType) {
            lock.lock()
            customError = AvengerDownloadError.invalidMediaResponse("Server sent webpage (\(contentType ?? "HTML")) instead of video — rotating bypass.")
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        if status == 416 {
            lock.lock()
            let doneAlready = existingOffset > 0
            lock.unlock()
            if doneAlready {
                completionHandler(.cancel)
                finish(error: nil)
                return
            }
        }

        guard (200...299).contains(status) else {
            lock.lock()
            customError = AvengerDownloadError.httpStatus(status)
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = partialFileURL else {
            completionHandler(.cancel)
            return
        }

        do {
            if status == 206 && existingOffset > 0 {
                if let rangeHeader = http.value(forHTTPHeaderField: "Content-Range"),
                   let totalStr = rangeHeader.split(separator: "/").last,
                   let parsedTotal = Int64(totalStr) {
                    totalExpected = parsedTotal
                } else if http.expectedContentLength > 0 {
                    totalExpected = existingOffset + http.expectedContentLength
                }

                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    FileManager.default.createFile(atPath: fileURL.path, contents: nil)
                }
                let fh = try FileHandle(forWritingTo: fileURL)
                try fh.seekToEnd()
                fileHandle = fh
            } else {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
                let fh = try FileHandle(forWritingTo: fileURL)
                fileHandle = fh
                existingOffset = 0
                writtenBytes = 0
                lastReportedBytes = 0
                validatedInitialBytes = false
                totalExpected = http.expectedContentLength > 0 ? http.expectedContentLength : 0
            }
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()

        if !validatedInitialBytes {
            validatedInitialBytes = true
            if AvengerMediaValidator.inspect(data: data) == .invalidHTML {
                customError = AvengerDownloadError.invalidMediaResponse("Server blocked download with HTML page.")
                lock.unlock()
                dataTask.cancel()
                return
            }
        }

        do {
            try fileHandle?.write(contentsOf: data)
        } catch {
            lock.unlock()
            dataTask.cancel()
            finish(error: error)
            return
        }

        writtenBytes += Int64(data.count)
        let now = Date()
        let dt = now.timeIntervalSince(lastUpdateTime)
        var shouldEmit = false
        var speed: Double = 0
        if dt >= 0.25 {
            speed = Double(max(0, writtenBytes - lastReportedBytes)) / dt
            lastUpdateTime = now
            lastReportedBytes = writtenBytes
            shouldEmit = true
        }
        let current = writtenBytes
        let expected = totalExpected
        let cb = onProgress
        lock.unlock()

        if shouldEmit {
            cb?(current, expected, speed)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let capturedCustom = customError
        lock.unlock()

        if let err = capturedCustom {
            finish(error: err)
        } else {
            finish(error: error)
        }
    }

    private func finish(error: Error?) {
        lock.lock()
        if didFinish {
            lock.unlock()
            return
        }
        didFinish = true
        try? fileHandle?.close()
        fileHandle = nil
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        lock.unlock()

        activeSession?.finishTasksAndInvalidate()
        if let err = error {
            cont?.resume(throwing: err)
        } else {
            cont?.resume(returning: ())
        }
    }
}

// MARK: - Optional 4-Connection Turbo Downloader (Auto-Falls Back to Stealth on Block)

private final class AvengerTurboChunkDownloader: NSObject, URLSessionDownloadDelegate {
    private let lock = NSLock()
    private var bytesByTask: [Int: Int64] = [:]
    private var completedFiles: [Int: URL] = [:]
    private var taskOrder: [Int: Int] = [:]
    private var totalExpected: Int64 = 0
    private var remaining = 0
    private var finished = false
    private var lastUpdate = Date()
    private var lastBytes: Int64 = 0

    private var onProgress: ((Int64, Int64, Double) -> Void)?
    private var continuation: CheckedContinuation<[URL], Error>?
    private var session: URLSession?
    private var tempDir: URL?

    func downloadChunks(requests: [URLRequest],
                        totalSize: Int64,
                        tempDir: URL,
                        onProgress: @escaping (Int64, Int64, Double) -> Void) async throws -> [URL] {
        self.totalExpected = totalSize
        self.remaining = requests.count
        self.onProgress = onProgress
        self.tempDir = tempDir
        self.lastUpdate = Date()
        self.lastBytes = 0

        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = max(6, requests.count)
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 3600

        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = urlSession

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.lock.lock()
                self.continuation = cont
                self.lock.unlock()

                for (idx, req) in requests.enumerated() {
                    let task = urlSession.downloadTask(with: req)
                    self.lock.lock()
                    self.taskOrder[task.taskIdentifier] = idx
                    self.bytesByTask[task.taskIdentifier] = 0
                    self.lock.unlock()
                    task.resume()
                }
            }
        } onCancel: {
            urlSession.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        lock.lock()
        bytesByTask[downloadTask.taskIdentifier] = totalBytesWritten
        let sum = bytesByTask.values.reduce(0, +)
        let now = Date()
        let dt = now.timeIntervalSince(lastUpdate)
        var shouldEmit = false
        var speed: Double = 0
        if dt >= 0.25 {
            speed = Double(max(0, sum - lastBytes)) / dt
            lastUpdate = now
            lastBytes = sum
            shouldEmit = true
        }
        let expected = totalExpected
        let cb = onProgress
        lock.unlock()

        if shouldEmit { cb?(sum, expected, speed) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                failAll(AvengerDownloadError.httpStatus(http.statusCode))
                return
            }
            if AvengerMediaValidator.isDisallowedContentType(http.value(forHTTPHeaderField: "Content-Type")) {
                failAll(AvengerDownloadError.invalidMediaResponse("Server sent HTML instead of video chunk."))
                return
            }
        }

        lock.lock()
        let idx = taskOrder[downloadTask.taskIdentifier] ?? 0
        let dir = tempDir ?? FileManager.default.temporaryDirectory
        lock.unlock()

        let dest = dir.appendingPathComponent("chunk_\(idx)_\(UUID().uuidString).tmp")
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
        } catch {
            failAll(error)
            return
        }

        lock.lock()
        completedFiles[idx] = dest
        remaining -= 1
        let isDone = (remaining == 0 && !finished)
        var ordered: [URL] = []
        if isDone {
            finished = true
            ordered = completedFiles.keys.sorted().compactMap { completedFiles[$0] }
        }
        let cont = isDone ? continuation : nil
        if isDone { continuation = nil }
        lock.unlock()

        if isDone {
            session.finishTasksAndInvalidate()
            cont?.resume(returning: ordered)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error { failAll(error) }
    }

    private func failAll(_ error: Error) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        lock.unlock()

        activeSession?.invalidateAndCancel()
        cont?.resume(throwing: error)
    }
}

// MARK: - Download Manager (Resumable, Network-Aware Auto-Resume, Media Validation & Anti-Block Bypass)

final class AvengerDownloadManager: ObservableObject {
    @Published var items: [AvengerDownloadTaskItem] = [] {
        didSet { saveItems() }
    }
    @Published var promptSaveItem: AvengerDownloadTaskItem?
    @Published var isNetworkOnline: Bool = true
    @Published var turboModeEnabled: Bool = false

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private let storageKey = "avenger_downloads_v2"
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "avenger.download.netmonitor")
    private var primaryUserAgent: String = AvengerDesktopSpoof.desktopPCUserAgent

    var downloadsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("AvengerDownloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    var partialsDirectory: URL {
        let dir = downloadsDirectory.appendingPathComponent("Partials", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    var activeCount: Int {
        items.filter { $0.status == .downloading || $0.status == .merging || $0.status == .waitingForNetwork }.count
    }

    init() {
        loadItems()
        startNetworkMonitor()
    }

    deinit {
        pathMonitor.cancel()
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            DispatchQueue.main.async {
                guard let self = self else { return }
                let wasOffline = !self.isNetworkOnline
                self.isNetworkOnline = online
                if online && (wasOffline || self.items.contains(where: { $0.status == .waitingForNetwork })) {
                    self.autoResumeWaitingDownloads()
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    func fileURL(for item: AvengerDownloadTaskItem) -> URL {
        downloadsDirectory.appendingPathComponent(item.localFileName)
    }

    private func partialFileURL(for itemID: UUID) -> URL {
        partialsDirectory.appendingPathComponent("\(itemID.uuidString).part")
    }

    private func hlsCacheDirectory(for itemID: UUID) -> URL {
        let dir = partialsDirectory.appendingPathComponent("HLS_\(itemID.uuidString)", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: Resolve Available Resolutions (Prioritizes Real Non-Ad Videos First)
    func resolveOptions(from detected: [AvengerDetectedVideo], webView: WKWebView) async -> [AvengerDetectedVideo] {
        var resolved: [AvengerDetectedVideo] = []
        var seenURLs = Set<String>()
        let ua = await MainActor.run { webView.customUserAgent ?? AvengerDesktopSpoof.desktopPCUserAgent }
        self.primaryUserAgent = ua

        for item in detected {
            if item.format == "HLS", let masterURL = URL(string: item.url) {
                let variants = await parseHLSVariants(
                    masterURL: masterURL,
                    baseTitle: item.title,
                    referer: item.referer,
                    ua: ua,
                    duration: item.durationSeconds,
                    isLikelyAd: item.isLikelyAd
                )
                if !variants.isEmpty {
                    for v in variants where !seenURLs.contains(v.url) {
                        seenURLs.insert(v.url)
                        resolved.append(v)
                    }
                    continue
                }
            }
            if !seenURLs.contains(item.url) {
                seenURLs.insert(item.url)
                resolved.append(item)
            }
        }

        // Put real (non-ad) videos first, then longer duration / higher resolution
        return resolved.sorted { a, b in
            if a.isLikelyAd != b.isLikelyAd { return !a.isLikelyAd }
            if a.sortScore != b.sortScore { return a.sortScore > b.sortScore }
            return a.durationSeconds > b.durationSeconds
        }
    }

    private func parseHLSVariants(masterURL: URL,
                                  baseTitle: String,
                                  referer: String,
                                  ua: String,
                                  duration: Double,
                                  isLikelyAd: Bool) async -> [AvengerDetectedVideo] {
        guard let (data, _) = try? await fetchWithBypassProfiles(url: masterURL, referer: referer, primaryUA: ua),
              let text = String(data: data, encoding: .utf8),
              text.contains("#EXT-X-STREAM-INF") else {
            return []
        }

        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var results: [AvengerDetectedVideo] = []
        var pendingInfo: String?

        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pendingInfo = line
            } else if let info = pendingInfo, !line.isEmpty, !line.hasPrefix("#") {
                if let variantURL = URL(string: line, relativeTo: masterURL)?.absoluteURL {
                    let (label, score) = extractHLSQuality(from: info)
                    results.append(
                        AvengerDetectedVideo(
                            title: baseTitle,
                            url: variantURL.absoluteString,
                            qualityLabel: label,
                            format: "HLS",
                            referer: referer,
                            sortScore: score,
                            estimatedBytes: nil,
                            durationSeconds: duration,
                            isLikelyAd: isLikelyAd
                        )
                    )
                }
                pendingInfo = nil
            }
        }
        return results
    }

    private func extractHLSQuality(from info: String) -> (String, Int) {
        if let range = info.range(of: "RESOLUTION=") {
            let tail = info[range.upperBound...]
            let token = tail.split(separator: ",").first.map(String.init) ?? ""
            let dims = token.lowercased().split(separator: "x")
            if dims.count == 2, let h = Int(dims[1]) {
                let tag: String
                if h >= 2160 { tag = "2160p 4K" }
                else if h >= 1440 { tag = "1440p QHD" }
                else if h >= 1080 { tag = "1080p Full HD" }
                else if h >= 720 { tag = "720p HD" }
                else if h >= 480 { tag = "480p SD" }
                else { tag = "\(h)p" }
                return (tag, h)
            }
        }
        if let range = info.range(of: "BANDWIDTH=") {
            let tail = info[range.upperBound...]
            let bwStr = tail.split(separator: ",").first.map(String.init) ?? ""
            if let bw = Int(bwStr) {
                let kbps = bw / 1000
                return ("\(kbps) kbps", kbps / 10)
            }
        }
        return ("HLS Stream", 500)
    }

    // MARK: Start, Pause, Resume, Auto-Resume, Cancel, Delete

    func startDownload(option: AvengerDetectedVideo, webView: WKWebView) {
        primaryUserAgent = webView.customUserAgent ?? AvengerDesktopSpoof.desktopPCUserAgent

        let safeBase = sanitizeFileName(option.title)
        let ext = option.format == "WEBM" ? "webm" : "mp4"
        let fileName = "\(safeBase)_\(Int(Date().timeIntervalSince1970)).\(ext)"

        let taskItem = AvengerDownloadTaskItem(
            title: option.title.isEmpty ? "Video" : option.title,
            qualityLabel: option.qualityLabel,
            sourceURL: option.url,
            refererURL: option.referer,
            format: option.format,
            localFileName: fileName,
            status: .downloading,
            progress: 0.0,
            downloadedBytes: 0,
            totalBytes: option.estimatedBytes ?? 0,
            speedBytesPerSec: 0,
            statusNote: "Connecting...",
            errorMessage: nil,
            useTurboMode: turboModeEnabled
        )

        items.insert(taskItem, at: 0)
        launchDownloadJob(for: taskItem.id)
    }

    func pauseDownload(_ id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].status = .paused
            items[idx].speedBytesPerSec = 0
            items[idx].statusNote = "Paused — tap Resume to continue"
        }
    }

    func resumeDownload(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        guard activeTasks[id] == nil else { return }
        items[idx].status = .downloading
        items[idx].errorMessage = nil
        items[idx].statusNote = "Resuming..."
        launchDownloadJob(for: id)
    }

    func autoResumeWaitingDownloads() {
        let waitingIDs = items.filter { $0.status == .waitingForNetwork }.map { $0.id }
        for id in waitingIDs {
            resumeDownload(id)
        }
    }

    func cancelDownload(_ id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        cleanupPartials(for: id)
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].status = .cancelled
            items[idx].speedBytesPerSec = 0
            items[idx].statusNote = nil
        }
    }

    func deleteDownload(_ item: AvengerDownloadTaskItem) {
        activeTasks[item.id]?.cancel()
        activeTasks.removeValue(forKey: item.id)
        cleanupPartials(for: item.id)
        try? FileManager.default.removeItem(at: fileURL(for: item))
        items.removeAll { $0.id == item.id }
    }

    private func cleanupPartials(for id: UUID) {
        try? FileManager.default.removeItem(at: partialFileURL(for: id))
        let hlsDir = partialsDirectory.appendingPathComponent("HLS_\(id.uuidString)", isDirectory: true)
        try? FileManager.default.removeItem(at: hlsDir)
    }

    // MARK: Core Resilient Download Orchestrator
    private func launchDownloadJob(for itemID: UUID) {
        guard let snapshotItem = items.first(where: { $0.id == itemID }),
              let url = URL(string: snapshotItem.sourceURL) else { return }

        let job = Task { [weak self] in
            guard let self = self else { return }
            let initialDestURL = self.downloadsDirectory.appendingPathComponent(snapshotItem.localFileName)

            do {
                if snapshotItem.format == "HLS" || snapshotItem.sourceURL.lowercased().contains(".m3u8") {
                    try await self.downloadResumableHLS(
                        playlistURL: url,
                        referer: snapshotItem.refererURL,
                        destinationURL: initialDestURL,
                        itemID: itemID
                    )
                } else {
                    try await self.downloadResumableDirect(
                        sourceURL: url,
                        referer: snapshotItem.refererURL,
                        useTurbo: snapshotItem.useTurboMode,
                        destinationURL: initialDestURL,
                        itemID: itemID
                    )
                }

                // Validate real media container & fix extension (.ts vs .mp4) so AVPlayer never shows crossed-out play!
                let finalURL = try self.validateAndFinalizeFile(at: initialDestURL)
                let finalFileName = finalURL.lastPathComponent
                let finalSize = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? Int64) ?? 0

                await MainActor.run {
                    if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                        self.items[idx].localFileName = finalFileName
                        self.items[idx].status = .completed
                        self.items[idx].progress = 1.0
                        self.items[idx].statusNote = nil
                        self.items[idx].errorMessage = nil
                        if finalSize > 0 {
                            self.items[idx].downloadedBytes = finalSize
                            self.items[idx].totalBytes = finalSize
                        }
                        self.items[idx].speedBytesPerSec = 0
                        self.promptSaveItem = self.items[idx]
                    }
                    self.activeTasks.removeValue(forKey: itemID)
                }
            } catch is CancellationError {
                await MainActor.run {
                    if let idx = self.items.firstIndex(where: { $0.id == itemID }),
                       self.items[idx].status == .downloading {
                        self.items[idx].status = .paused
                        self.items[idx].speedBytesPerSec = 0
                    }
                    self.activeTasks.removeValue(forKey: itemID)
                }
            } catch {
                await MainActor.run {
                    if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                        self.items[idx].speedBytesPerSec = 0
                        if avengerIsRecoverableNetworkError(error) {
                            self.items[idx].status = .waitingForNetwork
                            self.items[idx].statusNote = "Connection lost — waiting for network to auto-resume"
                            self.items[idx].errorMessage = error.localizedDescription
                        } else if let dlErr = error as? AvengerDownloadError, dlErr.isServerBlockOrExpired {
                            self.items[idx].status = .paused
                            self.items[idx].statusNote = "Server blocked or link expired"
                            self.items[idx].errorMessage = dlErr.localizedDescription
                        } else {
                            self.items[idx].status = .failed
                            self.items[idx].statusNote = nil
                            self.items[idx].errorMessage = error.localizedDescription
                        }
                    }
                    self.activeTasks.removeValue(forKey: itemID)
                }
            }
        }

        activeTasks[itemID] = job
    }

    /// Ensures the finished file is real video (not HTML) and uses `.ts` for MPEG-TS streams so playback works properly
    private func validateAndFinalizeFile(at url: URL) throws -> URL {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if size < 4096 {
            try? FileManager.default.removeItem(at: url)
            throw AvengerDownloadError.invalidMediaResponse("Downloaded file was empty or blocked (\(size) bytes). Tap Refresh Link.")
        }

        let container = AvengerMediaValidator.inspectFile(at: url)
        switch container {
        case .invalidHTML:
            try? FileManager.default.removeItem(at: url)
            throw AvengerDownloadError.invalidMediaResponse("Server sent an HTML page instead of video. Tap Refresh Link and play the video first.")
        case .mpegTS:
            if url.pathExtension.lowercased() != "ts" {
                let tsURL = url.deletingPathExtension().appendingPathExtension("ts")
                try? FileManager.default.removeItem(at: tsURL)
                try FileManager.default.moveItem(at: url, to: tsURL)
                return tsURL
            }
            return url
        case .webm:
            if url.pathExtension.lowercased() != "webm" {
                let webmURL = url.deletingPathExtension().appendingPathExtension("webm")
                try? FileManager.default.removeItem(at: webmURL)
                try FileManager.default.moveItem(at: url, to: webmURL)
                return webmURL
            }
            return url
        case .mp4, .unknown:
            return url
        }
    }

    // MARK: Resumable Direct Video Download (With Bypass Rotation + Auto-Retry + Optional Turbo 4x)
    private func downloadResumableDirect(sourceURL: URL,
                                         referer: String,
                                         useTurbo: Bool,
                                         destinationURL: URL,
                                         itemID: UUID) async throws {
        let partialURL = partialFileURL(for: itemID)
        let profiles = AvengerBypassProfile.profiles(primaryUA: primaryUserAgent)

        let alreadyHavePartial = ((try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? Int64) ?? 0) > 0
        if useTurbo && !alreadyHavePartial {
            if let turboDone = try? await attemptSafeTurbo4x(
                sourceURL: sourceURL,
                referer: referer,
                profile: profiles[0],
                destinationURL: destinationURL,
                itemID: itemID
            ), turboDone {
                return
            }
            try Task.checkCancellation()
            await updateNote(itemID, "Switching to Stealth Resumable Bypass...")
        }

        var lastError: Error = AvengerDownloadError.httpStatus(410)

        for (profileIndex, profile) in profiles.enumerated() {
            try Task.checkCancellation()
            if profileIndex > 0 {
                await updateNote(itemID, "Bypassing block: \(profile.name)...")
            }

            var networkRetry = 0
            while networkRetry < 3 {
                try Task.checkCancellation()
                let req = await buildRequest(for: sourceURL, referer: referer, profile: profile)
                let streamer = AvengerStreamingDownloader()

                do {
                    try await streamer.stream(request: req, to: partialURL) { [weak self] written, expected, speed in
                        DispatchQueue.main.async {
                            guard let self = self, let idx = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                            self.items[idx].downloadedBytes = written
                            if expected > 0 {
                                self.items[idx].totalBytes = expected
                                self.items[idx].progress = min(0.98, Double(written) / Double(expected))
                            }
                            self.items[idx].speedBytesPerSec = speed
                            self.items[idx].statusNote = profileIndex == 0 ? nil : "Bypass active: \(profile.name)"
                        }
                    }

                    try? FileManager.default.removeItem(at: destinationURL)
                    try FileManager.default.moveItem(at: partialURL, to: destinationURL)
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                    if avengerIsRecoverableNetworkError(error) {
                        networkRetry += 1
                        if networkRetry < 3 {
                            await updateNote(itemID, "Network interrupted — retrying (\(networkRetry)/3)...")
                            try await Task.sleep(nanoseconds: UInt64(networkRetry * 2) * 1_000_000_000)
                            continue
                        } else {
                            throw error
                        }
                    } else if let dlErr = error as? AvengerDownloadError, dlErr.isServerBlockOrExpired {
                        // Delete corrupt partial if it was an HTML block response
                        if case .invalidMediaResponse = dlErr {
                            try? FileManager.default.removeItem(at: partialURL)
                        }
                        break
                    } else {
                        break
                    }
                }
            }
        }

        throw lastError
    }

    private func attemptSafeTurbo4x(sourceURL: URL,
                                    referer: String,
                                    profile: AvengerBypassProfile,
                                    destinationURL: URL,
                                    itemID: UUID) async throws -> Bool {
        var probeReq = await buildRequest(for: sourceURL, referer: referer, profile: profile)
        probeReq.setValue("bytes=0-1", forHTTPHeaderField: "Range")

        let (_, resp) = try await URLSession.shared.data(for: probeReq)
        guard let http = resp as? HTTPURLResponse,
              http.statusCode == 206,
              !AvengerMediaValidator.isDisallowedContentType(http.value(forHTTPHeaderField: "Content-Type")),
              let rangeStr = http.value(forHTTPHeaderField: "Content-Range"),
              let totalPart = rangeStr.split(separator: "/").last,
              let totalSize = Int64(totalPart),
              totalSize >= 5_000_000 else {
            return false
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("turbo_\(itemID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let baseReq = await buildRequest(for: sourceURL, referer: referer, profile: profile)
        let chunks = 4
        let chunkSize = totalSize / Int64(chunks)
        var requests: [URLRequest] = []
        for i in 0..<chunks {
            let start = Int64(i) * chunkSize
            let end = (i == chunks - 1) ? (totalSize - 1) : (start + chunkSize - 1)
            var req = baseReq
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            requests.append(req)
        }

        await updateNote(itemID, "Turbo 4x Speed...")
        let turbo = AvengerTurboChunkDownloader()
        let parts = try await turbo.downloadChunks(requests: requests, totalSize: totalSize, tempDir: tempDir) { [weak self] written, expected, speed in
            DispatchQueue.main.async {
                guard let self = self, let idx = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                self.items[idx].downloadedBytes = written
                self.items[idx].totalBytes = expected
                self.items[idx].speedBytesPerSec = speed
                if expected > 0 {
                    self.items[idx].progress = min(0.98, Double(written) / Double(expected))
                }
            }
        }

        await MainActor.run {
            if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                self.items[idx].status = .merging
                self.items[idx].progress = 0.99
            }
        }
        try mergeFiles(parts, into: destinationURL)
        return true
    }

    // MARK: Resumable HLS (.m3u8) Downloader (Persistent Segment Cache + TS Cleaning + Anti-Block Bypass)
    private func downloadResumableHLS(playlistURL: URL,
                                      referer: String,
                                      destinationURL: URL,
                                      itemID: UUID) async throws {
        let (data, activeProfile) = try await fetchWithBypassProfiles(url: playlistURL, referer: referer, primaryUA: primaryUserAgent)
        guard var playlistText = String(data: data, encoding: .utf8),
              playlistText.contains("#EXTM3U") else {
            throw AvengerDownloadError.invalidPlaylist("Server did not return a valid HLS playlist. Tap Refresh Link.")
        }

        var activeBaseURL = playlistURL

        if playlistText.contains("#EXT-X-STREAM-INF") {
            let variants = await parseHLSVariants(
                masterURL: playlistURL,
                baseTitle: "Video",
                referer: referer,
                ua: activeProfile.userAgent,
                duration: 0,
                isLikelyAd: false
            )
            if let best = variants.sorted(by: { $0.sortScore > $1.sortScore }).first,
               let bestURL = URL(string: best.url) {
                activeBaseURL = bestURL
                let (vData, _) = try await fetchWithBypassProfiles(url: bestURL, referer: referer, primaryUA: activeProfile.userAgent)
                if let vText = String(data: vData, encoding: .utf8) {
                    playlistText = vText
                }
            }
        }

        if playlistText.contains("#EXT-X-KEY") && !playlistText.contains("METHOD=NONE") {
            throw AvengerDownloadError.encryptedStream
        }

        var segmentURLs: [URL] = []
        let lines = playlistText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        for line in lines {
            if line.hasPrefix("#EXT-X-MAP:") {
                if let uriRange = line.range(of: "URI=\"") {
                    let tail = line[uriRange.upperBound...]
                    if let endQuote = tail.firstIndex(of: "\"") {
                        let uri = String(tail[..<endQuote])
                        if let initURL = URL(string: uri, relativeTo: activeBaseURL)?.absoluteURL {
                            segmentURLs.append(initURL)
                        }
                    }
                }
            } else if !line.isEmpty && !line.hasPrefix("#") {
                if let segURL = URL(string: line, relativeTo: activeBaseURL)?.absoluteURL {
                    segmentURLs.append(segURL)
                }
            }
        }

        guard !segmentURLs.isEmpty else { throw AvengerDownloadError.noSegments }

        let cacheDir = hlsCacheDirectory(for: itemID)
        let totalSegments = segmentURLs.count
        var completedCount = 0
        var existingBytes: Int64 = 0
        var pendingIndices: [Int] = []

        for idx in 0..<totalSegments {
            let segFile = cacheDir.appendingPathComponent("seg_\(idx).ts")
            if let size = (try? FileManager.default.attributesOfItem(atPath: segFile.path)[.size] as? Int64), size > 0 {
                completedCount += 1
                existingBytes += size
            } else {
                pendingIndices.append(idx)
            }
        }

        let startTime = Date()
        var sessionBytes: Int64 = 0
        let concurrency = 3

        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let allProfiles = AvengerBypassProfile.profiles(primaryUA: primaryUserAgent)
        var nextPos = 0

        try await withThrowingTaskGroup(of: Int64.self) { group in
            func enqueue(_ segIdx: Int) {
                let segURL = segmentURLs[segIdx]
                let destFile = cacheDir.appendingPathComponent("seg_\(segIdx).ts")
                group.addTask {
                    try Task.checkCancellation()
                    let rawData = try await self.downloadSingleSegmentWithRetry(
                        url: segURL,
                        referer: referer,
                        profiles: allProfiles,
                        session: session
                    )
                    // Strip disguised image headers if movie host prepended fake PNG/GIF bytes before 0x47
                    let cleanedData = AvengerMediaValidator.cleanSegmentData(rawData)
                    try cleanedData.write(to: destFile)
                    return Int64(cleanedData.count)
                }
            }

            while nextPos < min(concurrency, pendingIndices.count) {
                enqueue(pendingIndices[nextPos])
                nextPos += 1
            }

            for try await bytes in group {
                completedCount += 1
                sessionBytes += bytes
                let totalNow = existingBytes + sessionBytes
                let elapsed = max(0.25, Date().timeIntervalSince(startTime))
                let speed = Double(sessionBytes) / elapsed
                let progress = min(0.98, Double(completedCount) / Double(totalSegments))
                let estTotal = Int64(Double(totalNow) / max(0.01, progress))

                await MainActor.run {
                    if let row = self.items.firstIndex(where: { $0.id == itemID }) {
                        self.items[row].progress = progress
                        self.items[row].downloadedBytes = totalNow
                        self.items[row].totalBytes = estTotal
                        self.items[row].speedBytesPerSec = speed
                        self.items[row].statusNote = "Segment \(completedCount)/\(totalSegments)"
                    }
                }

                if nextPos < pendingIndices.count {
                    enqueue(pendingIndices[nextPos])
                    nextPos += 1
                }
            }
        }

        await MainActor.run {
            if let row = self.items.firstIndex(where: { $0.id == itemID }) {
                self.items[row].status = .merging
                self.items[row].progress = 0.99
                self.items[row].statusNote = "Combining video segments..."
            }
        }

        let ordered = (0..<totalSegments).map { cacheDir.appendingPathComponent("seg_\($0).ts") }
        try mergeFiles(ordered, into: destinationURL)
        try? FileManager.default.removeItem(at: cacheDir)
    }

    private func downloadSingleSegmentWithRetry(url: URL,
                                                referer: String,
                                                profiles: [AvengerBypassProfile],
                                                session: URLSession) async throws -> Data {
        var lastError: Error = AvengerDownloadError.httpStatus(410)
        for profile in profiles {
            for attempt in 0..<2 {
                try Task.checkCancellation()
                let req = await buildRequest(for: url, referer: referer, profile: profile)
                do {
                    let (data, resp) = try await session.data(for: req)
                    if let http = resp as? HTTPURLResponse {
                        if (200...299).contains(http.statusCode) {
                            if AvengerMediaValidator.isDisallowedContentType(http.value(forHTTPHeaderField: "Content-Type")) ||
                               AvengerMediaValidator.inspect(data: data) == .invalidHTML {
                                lastError = AvengerDownloadError.invalidMediaResponse("Segment blocked with HTML page.")
                                break
                            }
                            return data
                        }
                        lastError = AvengerDownloadError.httpStatus(http.statusCode)
                        if http.statusCode == 403 || http.statusCode == 410 || http.statusCode == 429 || http.statusCode == 503 {
                            break
                        }
                    } else {
                        return data
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                    if avengerIsRecoverableNetworkError(error) && attempt == 0 {
                        try await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }
                    throw error
                }
            }
        }
        throw lastError
    }

    private func fetchWithBypassProfiles(url: URL,
                                         referer: String,
                                         primaryUA: String) async throws -> (Data, AvengerBypassProfile) {
        let profiles = AvengerBypassProfile.profiles(primaryUA: primaryUA)
        var lastError: Error = AvengerDownloadError.httpStatus(410)

        for profile in profiles {
            try Task.checkCancellation()
            let req = await buildRequest(for: url, referer: referer, profile: profile)
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) {
                        if AvengerMediaValidator.inspect(data: data) == .invalidHTML {
                            lastError = AvengerDownloadError.invalidMediaResponse("Server returned HTML page.")
                            continue
                        }
                        return (data, profile)
                    }
                    lastError = AvengerDownloadError.httpStatus(http.statusCode)
                } else {
                    return (data, profile)
                }
            } catch {
                lastError = error
                if avengerIsRecoverableNetworkError(error) {
                    throw error
                }
            }
        }
        throw lastError
    }

    // MARK: Request Builder & Disk Merge
    private func buildRequest(for url: URL, referer: String, profile: AvengerBypassProfile) async -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        switch profile.refererMode {
        case .fullPage:
            if !referer.isEmpty {
                req.setValue(referer, forHTTPHeaderField: "Referer")
            }
        case .rootDomain:
            if let refURL = URL(string: referer), let scheme = refURL.scheme, let host = refURL.host {
                req.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
            }
        case .none:
            break
        }

        if profile.includeOrigin,
           let refURL = URL(string: referer),
           let scheme = refURL.scheme,
           let host = refURL.host {
            req.setValue("\(scheme)://\(host)", forHTTPHeaderField: "Origin")
        }

        if profile.includeSecFetch {
            req.setValue("video", forHTTPHeaderField: "Sec-Fetch-Dest")
            req.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode")
            let sameSite = (URL(string: referer)?.host == url.host)
            req.setValue(sameSite ? "same-origin" : "cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
        }

        if profile.includeCookies, let cookieStr = await cookieHeader(for: url) {
            req.setValue(cookieStr, forHTTPHeaderField: "Cookie")
        }
        return req
    }

    private func cookieHeader(for url: URL) async -> String? {
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { all in
                    cont.resume(returning: all)
                }
            }
        }
        let host = (url.host ?? "").lowercased()
        let matching = cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return host == domain || host.hasSuffix("." + domain)
        }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private func mergeFiles(_ parts: [URL], into destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        if parts.count == 1 {
            try FileManager.default.moveItem(at: parts[0], to: destination)
            return
        }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }

        let bufferSize = 1_048_576
        for part in parts {
            let reader = try FileHandle(forReadingFrom: part)
            defer { try? reader.close() }
            while true {
                let chunk = try reader.read(upToCount: bufferSize)
                if let chunk = chunk, !chunk.isEmpty {
                    try writer.write(contentsOf: chunk)
                } else {
                    break
                }
            }
        }
    }

    private func updateNote(_ id: UUID, _ note: String) async {
        await MainActor.run {
            if let idx = self.items.firstIndex(where: { $0.id == id }) {
                self.items[idx].statusNote = note
            }
        }
    }

    private func sanitizeFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(cleaned.prefix(45))
        return prefix.isEmpty ? "Video" : prefix
    }

    private func loadItems() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([AvengerDownloadTaskItem].self, from: data) else { return }
        items = decoded.map { item in
            var copy = item
            if copy.status == .downloading || copy.status == .merging {
                copy.status = .paused
                copy.speedBytesPerSec = 0
                copy.statusNote = "Paused when app closed — tap Resume"
            }
            return copy
        }
    }

    private func saveItems() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

// MARK: - Weak WKScriptMessageHandler Proxy

private final class AvengerWeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: AvengerTab?
    init(target: AvengerTab) { self.target = target }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleScriptMessage(message)
    }
}

// MARK: - Tab Model

final class AvengerTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate {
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
    @Published var detectedVideos: [AvengerDetectedVideo] = []

    let webView: WKWebView
    var onRecordHistory: ((String, String) -> Void)?
    var onOpenVideoPicker: (() -> Void)?
    var isAdaptiveDarkEnabled: Bool = false
    var isMobileMode: Bool = false

    private var observations: [NSKeyValueObservation] = []
    private var lastScrollY: CGFloat = 0

    init(isPrivate: Bool, adaptiveDark: Bool, isMobileMode: Bool) {
        self.isPrivate = isPrivate
        self.isAdaptiveDarkEnabled = adaptiveDark
        self.isMobileMode = isMobileMode

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = isMobileMode ? .mobile : .desktop
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        if isPrivate {
            config.websiteDataStore = .nonPersistent()
        }

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        webView.configuration.userContentController.add(AvengerWeakScriptHandler(target: self), name: "avengerVideo")
        configureUserScripts(mobileEnabled: isMobileMode)

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.delegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor.systemBackground
        webView.customUserAgent = isMobileMode ? nil : AvengerDesktopSpoof.desktopPCUserAgent
        setupObservers()
    }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "avengerVideo")
    }

    private func configureUserScripts(mobileEnabled: Bool) {
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()

        if !mobileEnabled {
            ucc.addUserScript(WKUserScript(
                source: AvengerDesktopSpoof.spoofJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }

        ucc.addUserScript(WKUserScript(
            source: AvengerVideoSniffer.networkHookJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))

        ucc.addUserScript(WKUserScript(
            source: AvengerVideoSniffer.videoOverlayJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        ))
    }

    /// Clears old/ad video URLs and re-scans the currently active video on the page
    func refreshDetectedVideos() {
        detectedVideos.removeAll()
        let js = "if (window.__avengerResetAndRescan) { window.__avengerResetAndRescan(); }"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        if type == "stream" {
            guard let url = body["url"] as? String, !url.isEmpty else { return }
            let quality = (body["quality"] as? String) ?? "Direct Video"
            let format = (body["format"] as? String) ?? "MP4"
            let title = (body["title"] as? String) ?? self.title
            let referer = (body["referer"] as? String) ?? self.urlString
            let size = (body["size"] as? NSNumber)?.int64Value ?? 0
            let duration = (body["duration"] as? NSNumber)?.doubleValue ?? 0
            let isAd = (body["isAd"] as? Bool) ?? false

            let detected = AvengerDetectedVideo(
                title: title,
                url: url,
                qualityLabel: quality,
                format: format,
                referer: referer,
                sortScore: Self.qualityScore(for: quality, format: format),
                estimatedBytes: size > 0 ? size : nil,
                durationSeconds: duration,
                isLikelyAd: isAd
            )

            DispatchQueue.main.async {
                if let existingIdx = self.detectedVideos.firstIndex(where: { $0.url == detected.url }) {
                    // Update duration if we learned it once playback started
                    if detected.durationSeconds > 0 {
                        self.detectedVideos[existingIdx].durationSeconds = detected.durationSeconds
                        self.detectedVideos[existingIdx].isLikelyAd = detected.isLikelyAd
                    }
                } else {
                    self.detectedVideos.append(detected)
                }
            }
        } else if type == "openPicker" {
            DispatchQueue.main.async {
                self.onOpenVideoPicker?()
            }
        } else if type == "clearStreams" {
            DispatchQueue.main.async {
                self.detectedVideos.removeAll()
            }
        }
    }

    private static func qualityScore(for label: String, format: String) -> Int {
        let lower = label.lowercased()
        if lower.contains("2160") || lower.contains("4k") { return 2160 }
        if lower.contains("1440") { return 1440 }
        if lower.contains("1080") { return 1080 }
        if lower.contains("720") { return 720 }
        if lower.contains("480") { return 480 }
        if lower.contains("360") { return 360 }
        if lower.contains("240") { return 240 }
        return format == "MP4" ? 800 : 750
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
                    if self.urlString != url.absoluteString {
                        self.detectedVideos.removeAll()
                    }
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

    private func buildRequest(for url: URL) -> URLRequest {
        var finalURL = url
        if !isMobileMode, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let host = comps.host, host.lowercased().hasPrefix("m.") {
            comps.host = "www." + String(host.dropFirst(2))
            if let upgraded = comps.url {
                finalURL = upgraded
            }
        }

        var request = URLRequest(url: finalURL)
        if !isMobileMode {
            request.setValue(AvengerDesktopSpoof.desktopPCUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("?0", forHTTPHeaderField: "Sec-CH-UA-Mobile")
            request.setValue("\"Windows\"", forHTTPHeaderField: "Sec-CH-UA-Platform")
            request.setValue("\"Google Chrome\";v=\"131\", \"Chromium\";v=\"131\", \"Not_A Brand\";v=\"24\"", forHTTPHeaderField: "Sec-CH-UA")
        }
        return request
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
        detectedVideos.removeAll()
        urlString = url.absoluteString
        displayHost = Self.cleanHost(from: url)
        title = displayHost
        webView.load(buildRequest(for: url))
    }

    func goHome() {
        webView.stopLoading()
        isStartPage = true
        isScrolledCompact = false
        detectedVideos.removeAll()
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
        let js = enabled ? AvengerDarkModeScript.enableJS : AvengerDarkModeScript.disableJS
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func applyMobileMode(_ mobileEnabled: Bool, reload: Bool = true) {
        isMobileMode = mobileEnabled
        webView.configuration.defaultWebpagePreferences.preferredContentMode = mobileEnabled ? .mobile : .desktop
        webView.customUserAgent = mobileEnabled ? nil : AvengerDesktopSpoof.desktopPCUserAgent
        configureUserScripts(mobileEnabled: mobileEnabled)

        if reload && !isStartPage {
            detectedVideos.removeAll()
            if let currentURL = webView.url {
                webView.load(buildRequest(for: currentURL))
            } else {
                webView.reload()
            }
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
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = isMobileMode ? .mobile : .desktop
        preferences.allowsContentJavaScript = true
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !isMobileMode {
            webView.evaluateJavaScript(AvengerDesktopSpoof.spoofJS, completionHandler: nil)
        }
        webView.evaluateJavaScript(AvengerVideoSniffer.videoOverlayJS, completionHandler: nil)
        if isAdaptiveDarkEnabled {
            webView.evaluateJavaScript(AvengerDarkModeScript.enableJS, completionHandler: nil)
        }
        guard !isPrivate, !isStartPage, let url = webView.url?.absoluteString else { return }
        let pageTitle = (webView.title ?? "").isEmpty ? displayHost : (webView.title ?? displayHost)
        onRecordHistory?(pageTitle, url)
    }

    // MARK: WKUIDelegate
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(buildRequest(for: url))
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

// MARK: - Browser Store

final class AvengerBrowserStore: ObservableObject {
    @Published var normalTabs: [AvengerTab] = []
    @Published var privateTabs: [AvengerTab] = []
    @Published var isPrivateMode: Bool = false {
        didSet { bindActiveTabObserver() }
    }
    @Published var activeNormalTabID: UUID
    @Published var activePrivateTabID: UUID

    @Published var startPageSection: AvengerStartSection = .favorites
    @Published var favorites: [AvengerFavorite] = [] { didSet { saveFavorites() } }
    @Published var history: [AvengerHistoryEntry] = [] { didSet { saveHistory() } }
    @Published var readingList: [AvengerReadingItem] = [] { didSet { saveReadingList() } }

    @Published var adaptiveDarkMode: Bool {
        didSet {
            UserDefaults.standard.set(adaptiveDarkMode, forKey: Keys.adaptiveDark)
            (normalTabs + privateTabs).forEach { $0.applyAdaptiveDarkMode(adaptiveDarkMode) }
        }
    }

    /// Always defaults to false on every app launch (Desktop PC Mode by default).
    @Published var isMobileMode: Bool = false {
        didSet {
            (normalTabs + privateTabs).forEach { $0.applyMobileMode(isMobileMode) }
        }
    }

    @Published var showWhatsNewCard: Bool {
        didSet { UserDefaults.standard.set(showWhatsNewCard, forKey: Keys.whatsNew) }
    }

    @Published var showAllFavorites: Bool = true
    @Published var showVideoResolutionPicker: Bool = false

    private var activeTabCancellable: AnyCancellable?

    private enum Keys {
        static let favorites = "avenger_favorites_v2"
        static let history = "avenger_history_v2"
        static let readingList = "avenger_reading_list_v2"
        static let adaptiveDark = "avenger_adaptive_dark_v2"
        static let whatsNew = "avenger_whats_new_v2"
    }

    init() {
        let savedDark = UserDefaults.standard.bool(forKey: Keys.adaptiveDark)
        let savedWhatsNew = UserDefaults.standard.object(forKey: Keys.whatsNew) as? Bool ?? true

        self.adaptiveDarkMode = savedDark
        self.showWhatsNewCard = savedWhatsNew
        self.isMobileMode = false

        let initialNormal = AvengerTab(isPrivate: false, adaptiveDark: savedDark, isMobileMode: false)
        let initialPrivate = AvengerTab(isPrivate: true, adaptiveDark: savedDark, isMobileMode: false)
        self.normalTabs = [initialNormal]
        self.privateTabs = [initialPrivate]
        self.activeNormalTabID = initialNormal.id
        self.activePrivateTabID = initialPrivate.id

        loadStoredData()
        attachCallbacks(to: initialNormal)
        attachCallbacks(to: initialPrivate)
        bindActiveTabObserver()
    }

    var currentTabs: [AvengerTab] {
        isPrivateMode ? privateTabs : normalTabs
    }

    var activeTab: AvengerTab {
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

    private func attachCallbacks(to tab: AvengerTab) {
        if !tab.isPrivate {
            tab.onRecordHistory = { [weak self] title, url in
                DispatchQueue.main.async {
                    self?.recordHistory(title: title, url: url)
                }
            }
        }
        tab.onOpenVideoPicker = { [weak self] in
            DispatchQueue.main.async {
                self?.showVideoResolutionPicker = true
            }
        }
    }

    func selectTab(_ tab: AvengerTab) {
        if isPrivateMode {
            activePrivateTabID = tab.id
        } else {
            activeNormalTabID = tab.id
        }
        bindActiveTabObserver()
    }

    @discardableResult
    func createNewTab(inPrivate: Bool? = nil) -> AvengerTab {
        let privateFlag = inPrivate ?? isPrivateMode
        let tab = AvengerTab(isPrivate: privateFlag, adaptiveDark: adaptiveDarkMode, isMobileMode: isMobileMode)
        attachCallbacks(to: tab)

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

    func closeTab(_ tab: AvengerTab) {
        if tab.isPrivate {
            privateTabs.removeAll { $0.id == tab.id }
            if privateTabs.isEmpty {
                let fresh = AvengerTab(isPrivate: true, adaptiveDark: adaptiveDarkMode, isMobileMode: isMobileMode)
                attachCallbacks(to: fresh)
                privateTabs = [fresh]
                activePrivateTabID = fresh.id
            } else if activePrivateTabID == tab.id {
                activePrivateTabID = privateTabs.last!.id
            }
        } else {
            normalTabs.removeAll { $0.id == tab.id }
            if normalTabs.isEmpty {
                let fresh = AvengerTab(isPrivate: false, adaptiveDark: adaptiveDarkMode, isMobileMode: isMobileMode)
                attachCallbacks(to: fresh)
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
            let fresh = AvengerTab(isPrivate: true, adaptiveDark: adaptiveDarkMode, isMobileMode: isMobileMode)
            attachCallbacks(to: fresh)
            privateTabs = [fresh]
            activePrivateTabID = fresh.id
        } else {
            let fresh = AvengerTab(isPrivate: false, adaptiveDark: adaptiveDarkMode, isMobileMode: isMobileMode)
            attachCallbacks(to: fresh)
            normalTabs = [fresh]
            activeNormalTabID = fresh.id
        }
        bindActiveTabObserver()
    }

    func addFavorite(title: String, url: String) {
        let palette = ["#00A884", "#E91E63", "#FF6B00", "#1E88E5", "#F9A825", "#8E24AA", "#455A64", "#D81B60"]
        let color = palette[favorites.count % palette.count]
        var normalized = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.lowercased().hasPrefix("http://") && !normalized.lowercased().hasPrefix("https://") {
            normalized = "https://\(normalized)"
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites.append(AvengerFavorite(title: cleanTitle.isEmpty ? normalized : cleanTitle, url: normalized, colorHex: color))
    }

    func removeFavorite(_ item: AvengerFavorite) {
        favorites.removeAll { $0.id == item.id }
    }

    func addToReadingList(title: String, url: String) {
        guard !url.isEmpty else { return }
        readingList.removeAll { $0.url == url }
        readingList.insert(AvengerReadingItem(title: title.isEmpty ? url : title, url: url, addedDate: Date()), at: 0)
    }

    func removeFromReadingList(_ item: AvengerReadingItem) {
        readingList.removeAll { $0.id == item.id }
    }

    func recordHistory(title: String, url: String) {
        guard !url.isEmpty, url != "about:blank" else { return }
        if let first = history.first, first.url == url { return }
        history.insert(AvengerHistoryEntry(title: title, url: url, date: Date()), at: 0)
        if history.count > 200 {
            history = Array(history.prefix(200))
        }
    }

    func clearHistory() {
        history.removeAll()
    }

    private func loadStoredData() {
        if let data = UserDefaults.standard.data(forKey: Keys.favorites),
           let decoded = try? JSONDecoder().decode([AvengerFavorite].self, from: data), !decoded.isEmpty {
            favorites = decoded
        } else {
            favorites = [
                AvengerFavorite(title: "Google", url: "https://www.google.com", colorHex: "#1E88E5"),
                AvengerFavorite(title: "YouTube", url: "https://www.youtube.com", colorHex: "#E91E63"),
                AvengerFavorite(title: "GitHub", url: "https://github.com", colorHex: "#2D333B"),
                AvengerFavorite(title: "Wikipedia", url: "https://www.wikipedia.org", colorHex: "#546E7A"),
                AvengerFavorite(title: "123Apps", url: "https://123apps.com", colorHex: "#29B6F6"),
                AvengerFavorite(title: "TinyWow", url: "https://tinywow.com", colorHex: "#3949AB"),
                AvengerFavorite(title: "Instagram", url: "https://www.instagram.com", colorHex: "#D81B60"),
                AvengerFavorite(title: "ChatGPT", url: "https://chatgpt.com", colorHex: "#00A884")
            ]
        }

        if let data = UserDefaults.standard.data(forKey: Keys.history),
           let decoded = try? JSONDecoder().decode([AvengerHistoryEntry].self, from: data) {
            history = decoded
        }

        if let data = UserDefaults.standard.data(forKey: Keys.readingList),
           let decoded = try? JSONDecoder().decode([AvengerReadingItem].self, from: data) {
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

// MARK: - UIKit Bridges (Includes Native MP4 + Localhost TS Player)

private struct AvengerWebViewContainer: UIViewRepresentable {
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

private struct AvengerAddressField: UIViewRepresentable {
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
            DispatchQueue.main.async { uiView.becomeFirstResponder() }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async { uiView.resignFirstResponder() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AvengerAddressField
        init(_ parent: AvengerAddressField) { self.parent = parent }

        @objc func textChanged(_ sender: UITextField) {
            parent.text = sender.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                if !self.parent.isFocused { self.parent.isFocused = true }
                textField.selectAll(nil)
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                if self.parent.isFocused { self.parent.isFocused = false }
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onCommit()
            textField.resignFirstResponder()
            return true
        }
    }
}

private struct AvengerShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct AvengerFileExportPicker: UIViewControllerRepresentable {
    let fileURL: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
        picker.shouldShowFileExtensions = true
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}

/// Automatically detects `.ts` (HLS MPEG-TS) vs `.mp4` and serves `.ts` via localhost HLS so AVPlayer plays it cleanly!
private struct AvengerVideoPlayerSheet: UIViewControllerRepresentable {
    let fileURL: URL

    final class Coordinator {
        var localServer: AvengerLocalTSServer?
        deinit {
            localServer?.stop()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let vc = AVPlayerViewController()
        let container = AvengerMediaValidator.inspectFile(at: fileURL)
        let playbackURL: URL

        if container == .mpegTS || fileURL.pathExtension.lowercased() == "ts" {
            let server = AvengerLocalTSServer()
            if let hlsURL = server.start(for: fileURL) {
                context.coordinator.localServer = server
                playbackURL = hlsURL
            } else {
                playbackURL = fileURL
            }
        } else {
            playbackURL = fileURL
        }

        let player = AVPlayer(url: playbackURL)
        vc.player = player
        player.play()
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        uiViewController.player?.pause()
        uiViewController.player = nil
        coordinator.localServer?.stop()
        coordinator.localServer = nil
    }
}

// MARK: - Video Resolution Picker Sheet (With One-Tap Refresh to Skip Ad Videos)

private struct AvengerVideoResolutionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tab: AvengerTab
    @ObservedObject var downloadManager: AvengerDownloadManager
    var onOpenDownloads: () -> Void

    @State private var options: [AvengerDetectedVideo] = []
    @State private var isResolving: Bool = true
    @State private var manualURL: String = ""

    var body: some View {
        NavigationStack {
            List {
                // One-tap Refresh banner when an ad video played first
                Section {
                    Button {
                        Task { await refreshActiveVideos() }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.clockwise.circle.fill")
                                .font(.title2)
                                .foregroundColor(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Refresh Video List (Skip Ad)")
                                    .font(.subheadline.bold())
                                    .foregroundColor(.primary)
                                Text("Wait for the ad to finish, then tap here to capture the real video")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if isResolving {
                                ProgressView()
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    Toggle(isOn: $downloadManager.turboModeEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Turbo 4x Speed")
                                .font(.subheadline.bold())
                            Text(downloadManager.turboModeEnabled
                                 ? "4 parallel chunks (auto-switches to Stealth if blocked)"
                                 : "Stealth Anti-Block Mode (best for strict servers & resume)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                if isResolving {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Scanning available video resolutions...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 8)
                } else if options.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No direct video stream captured yet.")
                            .font(.headline)
                        Text("Play the real video for 2 seconds after any ad finishes, then tap Refresh above.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    Section(header: Text("Select Resolution")) {
                        ForEach(options) { option in
                            Button {
                                downloadManager.startDownload(option: option, webView: tab.webView)
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    onOpenDownloads()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(option.isLikelyAd ? Color.orange.opacity(0.18) : Color.blue.opacity(0.18))
                                            .frame(width: 42, height: 42)
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.title2)
                                            .foregroundColor(option.isLikelyAd ? .orange : .blue)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(option.qualityLabel)
                                                .font(.headline)
                                                .foregroundColor(.primary)
                                            if option.isLikelyAd {
                                                Text("Ad?")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.orange.opacity(0.25)))
                                                    .foregroundColor(.orange)
                                            }
                                        }
                                        HStack(spacing: 8) {
                                            Text(option.format)
                                                .font(.caption.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(Color.blue.opacity(0.2)))
                                                .foregroundColor(.blue)
                                            let durText = avengerFormatDuration(option.durationSeconds)
                                            if !durText.isEmpty {
                                                Text(durText)
                                                    .font(.caption.bold())
                                                    .foregroundColor(.green)
                                            }
                                            if let bytes = option.estimatedBytes, bytes > 0 {
                                                Text(avengerFormatBytes(bytes))
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                            }
                                            Text(option.title)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }

                Section(header: Text("Direct Video Link (Optional)")) {
                    HStack {
                        TextField("Paste .mp4 or .m3u8 URL", text: $manualURL)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .autocorrectionDisabled()
                        Button("Download") {
                            let clean = manualURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            let fmt = clean.lowercased().contains(".m3u8") ? "HLS" : "MP4"
                            let item = AvengerDetectedVideo(
                                title: tab.title.isEmpty ? "Video" : tab.title,
                                url: clean,
                                qualityLabel: "Direct Link",
                                format: fmt,
                                referer: tab.urlString,
                                sortScore: 700,
                                estimatedBytes: nil
                            )
                            downloadManager.startDownload(option: item, webView: tab.webView)
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                onOpenDownloads()
                            }
                        }
                        .disabled(manualURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("Download Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        Task { await refreshActiveVideos() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            onOpenDownloads()
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
            }
            .refreshable {
                await refreshActiveVideos()
            }
            .task {
                isResolving = true
                options = await downloadManager.resolveOptions(from: tab.detectedVideos, webView: tab.webView)
                isResolving = false
            }
        }
    }

    private func refreshActiveVideos() async {
        isResolving = true
        await MainActor.run {
            tab.refreshDetectedVideos()
        }
        try? await Task.sleep(nanoseconds: 650_000_000)
        options = await downloadManager.resolveOptions(from: tab.detectedVideos, webView: tab.webView)
        isResolving = false
    }
}

// MARK: - Downloads List Sheet (With Pause, Resume, Wait-for-Network & Refresh Link)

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
                    HStack(spacing: 10) {
                        Image(systemName: "wifi.slash")
                            .foregroundColor(.orange)
                        Text("Offline — active downloads are paused and will auto-resume when network returns.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    .padding(.vertical, 4)
                }

                if downloadManager.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 42))
                            .foregroundColor(.secondary)
                        Text("No Downloads Yet")
                            .font(.headline)
                        Text("Open any video page and tap the floating Download button above the video.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(downloadManager.items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.headline)
                                        .lineLimit(2)
                                    Text("\(item.qualityLabel) • \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                statusBadge(for: item)
                            }

                            if item.status == .downloading || item.status == .merging {
                                ProgressView(value: item.progress)
                                    .tint(.blue)
                                HStack {
                                    Text(item.statusNote ?? "\(avengerFormatBytes(item.downloadedBytes)) / \(item.totalBytes > 0 ? avengerFormatBytes(item.totalBytes) : "...")")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    if item.status == .downloading {
                                        Text(avengerFormatSpeed(item.speedBytesPerSec))
                                            .font(.caption2.bold())
                                            .foregroundColor(.blue)
                                    }
                                }
                                if item.status == .downloading {
                                    HStack(spacing: 10) {
                                        Button {
                                            downloadManager.pauseDownload(item.id)
                                        } label: {
                                            Label("Pause", systemImage: "pause.fill")
                                                .font(.caption.bold())
                                        }
                                        .buttonStyle(.bordered)

                                        Button(role: .destructive) {
                                            downloadManager.cancelDownload(item.id)
                                        } label: {
                                            Label("Cancel", systemImage: "xmark")
                                                .font(.caption.bold())
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                            } else if item.status == .paused || item.status == .waitingForNetwork || item.status == .failed || item.status == .cancelled {
                                if item.progress > 0 {
                                    ProgressView(value: item.progress)
                                        .tint(.orange)
                                }
                                if let note = item.statusNote {
                                    Text(note)
                                        .font(.caption)
                                        .foregroundColor(.orange)
                                }
                                if let err = item.errorMessage {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundColor(.red)
                                }
                                HStack(spacing: 10) {
                                    Button {
                                        downloadManager.resumeDownload(item.id)
                                    } label: {
                                        Label("Resume", systemImage: "play.fill")
                                            .font(.caption.bold())
                                    }
                                    .buttonStyle(.borderedProminent)

                                    if !item.refererURL.isEmpty {
                                        Button {
                                            dismiss()
                                            onOpenSourcePage(item.refererURL)
                                        } label: {
                                            Label("Refresh Link", systemImage: "arrow.clockwise")
                                                .font(.caption.bold())
                                        }
                                        .buttonStyle(.bordered)
                                    }

                                    Spacer()
                                    if item.downloadedBytes > 0 {
                                        Text("\(avengerFormatBytes(item.downloadedBytes)) saved")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            } else if item.status == .completed {
                                HStack(spacing: 12) {
                                    Button {
                                        playItem = AvengerExportURL(url: downloadManager.fileURL(for: item))
                                    } label: {
                                        Label("Play", systemImage: "play.fill")
                                            .font(.caption.bold())
                                    }
                                    .buttonStyle(.borderedProminent)

                                    Button {
                                        exportItem = AvengerExportURL(url: downloadManager.fileURL(for: item))
                                    } label: {
                                        Label("Save to Files", systemImage: "folder.badge.plus")
                                            .font(.caption.bold())
                                    }
                                    .buttonStyle(.bordered)

                                    Spacer()

                                    if item.totalBytes > 0 {
                                        Text(avengerFormatBytes(item.totalBytes))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                downloadManager.deleteDownload(item)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $exportItem) { wrapper in
                AvengerFileExportPicker(fileURL: wrapper.url)
            }
            .sheet(item: $playItem) { wrapper in
                AvengerVideoPlayerSheet(fileURL: wrapper.url)
            }
        }
    }

    @ViewBuilder
    private func statusBadge(for item: AvengerDownloadTaskItem) -> some View {
        switch item.status {
        case .downloading:
            Text("\(Int(item.progress * 100))%")
                .font(.caption.bold())
                .foregroundColor(.blue)
        case .paused:
            Image(systemName: "pause.circle.fill")
                .foregroundColor(.orange)
        case .waitingForNetwork:
            Image(systemName: "wifi.exclamationmark")
                .foregroundColor(.orange)
        case .merging:
            Text("Finalizing")
                .font(.caption.bold())
                .foregroundColor(.orange)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.red)
        case .cancelled:
            Text("Cancelled")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - Abstract Start Page Wallpaper

private struct AvengerStartWallpaper: View {
    var isPrivate: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: isPrivate
                        ? [Color(avengerHex: "#1C1F2B"), Color(avengerHex: "#12141C"), Color(avengerHex: "#232838")]
                        : [Color(avengerHex: "#D6A3AD"), Color(avengerHex: "#452336"), Color(avengerHex: "#4B5D6B")],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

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
                            ? [Color(avengerHex: "#2C3245").opacity(0.6), Color(avengerHex: "#181C26").opacity(0.9)]
                            : [Color(avengerHex: "#3B1F30").opacity(0.85), Color(avengerHex: "#5A6C7A").opacity(0.75)],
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
                            ? [Color(avengerHex: "#202533").opacity(0.8), Color(avengerHex: "#11131B")]
                            : [Color(avengerHex: "#596978").opacity(0.8), Color(avengerHex: "#67798A").opacity(0.6)],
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

private struct AvengerFavoriteTile: View {
    let item: AvengerFavorite
    var size: CGFloat = 68

    private var faviconURL: URL? {
        guard let host = URL(string: item.url)?.host else { return nil }
        return URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\(host)")
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Color(avengerHex: item.colorHex))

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

// MARK: - Start Page View

private struct AvengerStartPageView: View {
    @ObservedObject var vm: AvengerBrowserStore
    @ObservedObject var downloadManager: AvengerDownloadManager
    var onOpenURL: (String) -> Void
    var onAddFavoriteTap: () -> Void
    var onSaveToFiles: (URL) -> Void
    var onPlayVideo: (URL) -> Void

    @State private var historySearch: String = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)

    var body: some View {
        ZStack {
            AvengerStartWallpaper(isPrivate: vm.isPrivateMode)

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(AvengerStartSection.allCases, id: \.self) { section in
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                vm.startPageSection = section
                            }
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: section.iconName)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 38)
                                    .background(
                                        Capsule()
                                            .fill(vm.startPageSection == section ? Color.black.opacity(0.28) : Color.clear)
                                    )

                                if section == .downloads && downloadManager.activeCount > 0 {
                                    Circle()
                                        .fill(Color.blue)
                                        .frame(width: 8, height: 8)
                                        .offset(x: -10, y: 6)
                                }
                            }
                        }
                    }
                }
                .padding(4)
                .avengerGlassCapsule()
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 14)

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
                        case .downloads:
                            downloadsSectionView
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 110)
                }
            }
        }
    }

    private var favoritesSectionView: some View {
        VStack(alignment: .leading, spacing: 22) {
            if vm.showWhatsNewCard {
                whatsNewAdaptiveDarkCard
            }

            HStack {
                Text(vm.isPrivateMode ? "Private Favorites" : "Favorites")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)

                Spacer()

                Button { onAddFavoriteTap() } label: {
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
                            AvengerFavoriteTile(item: item, size: 68)
                            Text(item.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(height: 32, alignment: .top)
                        }
                    }
                    .contextMenu {
                        Button { onOpenURL(item.url) } label: { Label("Open", systemImage: "safari") }
                        Button(role: .destructive) { vm.removeFavorite(item) } label: {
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

    private var bookmarksSectionView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Bookmarks")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button { onAddFavoriteTap() } label: {
                    Label("Add", systemImage: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .avengerGlassCapsule()
                }
            }

            glassListContainer {
                if vm.favorites.isEmpty {
                    emptyRow("No bookmarks yet.")
                } else {
                    ForEach(vm.favorites) { item in
                        HStack(spacing: 12) {
                            AvengerFavoriteTile(item: item, size: 36)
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
                            Button { vm.removeFavorite(item) } label: {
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

    private var readingListSectionView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reading List")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)

            glassListContainer {
                if vm.readingList.isEmpty {
                    emptyRow("Save pages from the page menu to read them later.")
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
                            Button { vm.removeFromReadingList(item) } label: {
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
                    Button { vm.clearHistory() } label: {
                        Text("Clear")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.red.opacity(0.9))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .avengerGlassCapsule()
                    }
                }
            }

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
            .avengerGlassCapsule(darkTint: true)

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

    private var downloadsSectionView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Downloads")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)

            glassListContainer {
                if downloadManager.items.isEmpty {
                    emptyRow("No downloaded videos yet.")
                } else {
                    ForEach(downloadManager.items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text("\(item.qualityLabel) • \(item.totalBytes > 0 ? avengerFormatBytes(item.totalBytes) : item.status.rawValue.capitalized)")
                                        .font(.system(size: 12))
                                        .foregroundColor(.white.opacity(0.7))
                                }
                                Spacer()
                                Button {
                                    downloadManager.deleteDownload(item)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundColor(.white.opacity(0.65))
                                }
                            }

                            if item.status == .downloading || item.status == .merging {
                                ProgressView(value: item.progress)
                                    .tint(.blue)
                                HStack {
                                    Text("\(Int(item.progress * 100))% • \(avengerFormatSpeed(item.speedBytesPerSec))")
                                        .font(.caption2)
                                        .foregroundColor(.white.opacity(0.8))
                                    Spacer()
                                    if item.status == .downloading {
                                        Button("Pause") { downloadManager.pauseDownload(item.id) }
                                            .font(.caption2.bold())
                                            .foregroundColor(.orange)
                                    }
                                    Button("Cancel") { downloadManager.cancelDownload(item.id) }
                                        .font(.caption2.bold())
                                        .foregroundColor(.red)
                                }
                            } else if item.status == .paused || item.status == .waitingForNetwork || item.status == .failed {
                                if let err = item.errorMessage ?? item.statusNote {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundColor(.orange)
                                }
                                HStack(spacing: 10) {
                                    Button {
                                        downloadManager.resumeDownload(item.id)
                                    } label: {
                                        Label("Resume", systemImage: "play.fill")
                                            .font(.caption.bold())
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.blue))
                                    }
                                    if !item.refererURL.isEmpty {
                                        Button {
                                            onOpenURL(item.refererURL)
                                        } label: {
                                            Label("Refresh Link", systemImage: "arrow.clockwise")
                                                .font(.caption.bold())
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6)
                                                .avengerGlassCapsule()
                                        }
                                    }
                                }
                            } else if item.status == .completed {
                                HStack(spacing: 10) {
                                    Button {
                                        onPlayVideo(downloadManager.fileURL(for: item))
                                    } label: {
                                        Label("Play", systemImage: "play.fill")
                                            .font(.caption.bold())
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.blue))
                                    }

                                    Button {
                                        onSaveToFiles(downloadManager.fileURL(for: item))
                                    } label: {
                                        Label("Save to Files", systemImage: "folder.badge.plus")
                                            .font(.caption.bold())
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .avengerGlassCapsule()
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 8)

                        if item.id != downloadManager.items.last?.id {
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

// MARK: - Tab Switcher Overlay

private struct AvengerTabSwitcherView: View {
    @ObservedObject var vm: AvengerBrowserStore
    @Binding var isPresented: Bool
    var onOpenDownloads: () -> Void

    @State private var isSearchingTabs: Bool = false
    @State private var tabSearchText: String = ""

    private var filteredTabs: [AvengerTab] {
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
                colors: [Color(avengerHex: "#2D3642"), Color(avengerHex: "#181E25"), Color(avengerHex: "#1C242D")],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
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
                        .avengerGlassCapsule()
                    } else {
                        Button {
                            withAnimation { isSearchingTabs = true }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .avengerGlassCircle()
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

                        Button {
                            withAnimation { isPresented = false }
                            onOpenDownloads()
                        } label: {
                            Label("Downloads", systemImage: "arrow.down.circle")
                        }

                        Toggle(isOn: $vm.isMobileMode) {
                            Label("Mobile Mode", systemImage: "iphone")
                        }

                        Toggle(isOn: $vm.adaptiveDarkMode) {
                            Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled")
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
                            .avengerGlassCircle()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)

                ScrollView(showsIndicators: false) {
                    if filteredTabs.count == 1, let singleTab = filteredTabs.first {
                        AvengerTabPreviewCard(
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
                                AvengerTabPreviewCard(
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
                            .avengerGlassCircle()
                    }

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
                    .avengerGlassCapsule(darkTint: true)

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

private struct AvengerTabPreviewCard: View {
    @ObservedObject var tab: AvengerTab
    @ObservedObject var vm: AvengerBrowserStore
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
                            Color(avengerHex: "#1C2128")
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
            AvengerStartWallpaper(isPrivate: tab.isPrivate)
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
                        AvengerFavoriteTile(item: fav, size: isSingleCard ? 46 : 28)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(isSingleCard ? 14 : 10)
        }
    }
}

// MARK: - Add Favorite Sheet

private struct AvengerAddFavoriteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var title: String
    @State var url: String
    var onSave: (String, String) -> Void

    var body: some View {
        NavigationStack {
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
    @StateObject private var vm = AvengerBrowserStore()
    @StateObject private var keyboard = AvengerKeyboardObserver()
    @StateObject private var downloadManager = AvengerDownloadManager()

    @State private var addressText: String = ""
    @State private var isAddressBarFocused: Bool = false
    @State private var showTabSwitcher: Bool = false
    @State private var showAddFavoriteSheet: Bool = false
    @State private var showShareSheet: Bool = false
    @State private var showDownloadsSheet: Bool = false
    @State private var exportFileToFiles: AvengerExportURL?
    @State private var playVideoFile: AvengerExportURL?
    @State private var didFlashRefresh: Bool = false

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
                    AvengerStartPageView(
                        vm: vm,
                        downloadManager: downloadManager,
                        onOpenURL: { openURL($0) },
                        onAddFavoriteTap: { showAddFavoriteSheet = true },
                        onSaveToFiles: { exportFileToFiles = AvengerExportURL(url: $0) },
                        onPlayVideo: { playVideoFile = AvengerExportURL(url: $0) }
                    )
                } else {
                    ZStack(alignment: .top) {
                        AvengerWebViewContainer(webView: vm.activeTab.webView)
                            .ignoresSafeArea(.keyboard, edges: .bottom)

                        if vm.activeTab.isLoading {
                            ProgressView(value: vm.activeTab.estimatedProgress)
                                .progressViewStyle(.linear)
                                .tint(.blue)
                        }
                    }
                }
            }

            // Layer 2: Floating Navigation Bar / Cropped Compact Pill + Video Download & Ad-Skip Refresh Pill
            if !showTabSwitcher {
                VStack(spacing: 8) {
                    Spacer()

                    if !vm.activeTab.isStartPage && !vm.activeTab.detectedVideos.isEmpty && !isAddressBarFocused && !keyboard.isVisible {
                        HStack(spacing: 8) {
                            Spacer()

                            // One-tap Refresh to clear pre-roll ad video & re-capture active video
                            Button {
                                vm.activeTab.refreshDetectedVideos()
                                withAnimation { didFlashRefresh = true }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                                    withAnimation { didFlashRefresh = false }
                                }
                            } label: {
                                Image(systemName: didFlashRefresh ? "checkmark" : "arrow.clockwise")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(didFlashRefresh ? .green : .white)
                                    .frame(width: 36, height: 36)
                                    .avengerGlassCircle(darkTint: true)
                            }

                            Button {
                                vm.showVideoResolutionPicker = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.blue)
                                    Text("Download Video (\(vm.activeTab.detectedVideos.count))")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .avengerGlassCapsule(darkTint: true)
                            }
                        }
                        .padding(.horizontal, 16)
                        .transition(.scale.combined(with: .opacity))
                    }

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

            // Layer 3: Tab Switcher
            if showTabSwitcher {
                AvengerTabSwitcherView(
                    vm: vm,
                    isPresented: $showTabSwitcher,
                    onOpenDownloads: { showDownloadsSheet = true }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(10)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showAddFavoriteSheet) {
            AvengerAddFavoriteSheet(
                title: vm.activeTab.isStartPage ? "" : vm.activeTab.title,
                url: vm.activeTab.isStartPage ? "" : vm.activeTab.urlString
            ) { title, url in
                vm.addFavorite(title: title, url: url)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = URL(string: vm.activeTab.urlString) {
                AvengerShareSheet(items: [url])
            }
        }
        .sheet(isPresented: $vm.showVideoResolutionPicker) {
            AvengerVideoResolutionSheet(
                tab: vm.activeTab,
                downloadManager: downloadManager,
                onOpenDownloads: { showDownloadsSheet = true }
            )
        }
        .sheet(isPresented: $showDownloadsSheet) {
            AvengerDownloadsSheet(
                downloadManager: downloadManager,
                onOpenSourcePage: { url in openURL(url) }
            )
        }
        .sheet(item: $exportFileToFiles) { wrapper in
            AvengerFileExportPicker(fileURL: wrapper.url)
        }
        .sheet(item: $playVideoFile) { wrapper in
            AvengerVideoPlayerSheet(fileURL: wrapper.url)
        }
        .alert("Download Complete", isPresented: Binding(
            get: { downloadManager.promptSaveItem != nil },
            set: { if !$0 { downloadManager.promptSaveItem = nil } }
        )) {
            if let item = downloadManager.promptSaveItem {
                Button("Save to Files") {
                    let url = downloadManager.fileURL(for: item)
                    downloadManager.promptSaveItem = nil
                    showDownloadsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        exportFileToFiles = AvengerExportURL(url: url)
                    }
                }
                Button("Play Video") {
                    let url = downloadManager.fileURL(for: item)
                    downloadManager.promptSaveItem = nil
                    showDownloadsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        playVideoFile = AvengerExportURL(url: url)
                    }
                }
                Button("Open Downloads") {
                    downloadManager.promptSaveItem = nil
                    showDownloadsSheet = true
                }
                Button("Later", role: .cancel) {
                    downloadManager.promptSaveItem = nil
                }
            }
        } message: {
            if let item = downloadManager.promptSaveItem {
                Text("\"\(item.title)\" (\(item.qualityLabel)) has finished downloading. Would you like to save it to the Files app?")
            }
        }
    }

    // MARK: Compact Cropped Domain Pill
    private var compactDomainPill: some View {
        Button {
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
                .avengerGlassCapsule(darkTint: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: Full Floating Liquid Glass Bottom Bar
    private var expandedBottomBar: some View {
        HStack(spacing: 10) {
            if !isAddressBarFocused {
                Button {
                    vm.activeTab.goBackOrHome()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(vm.activeTab.isStartPage ? .white.opacity(0.35) : .white)
                        .frame(width: 48, height: 48)
                        .avengerGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }
                .disabled(vm.activeTab.isStartPage)
            }

            HStack(spacing: 8) {
                if isAddressBarFocused {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))

                    AvengerAddressField(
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
            .avengerGlassCapsule(darkTint: !vm.activeTab.isStartPage || isAddressBarFocused)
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
                        .avengerGlassCircle(darkTint: true)
                }
            } else {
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
                    .avengerGlassCircle(darkTint: !vm.activeTab.isStartPage)
                }
            }
        }
    }

    // MARK: Page Options Menu
    private var pageOptionsMenu: some View {
        Menu {
            Section(vm.isMobileMode ? "Mode: Mobile" : "Mode: Desktop PC (Default)") {
                Toggle(isOn: $vm.isMobileMode) {
                    Label("Mobile Mode", systemImage: "iphone")
                }
            }

            Divider()

            Button {
                vm.showVideoResolutionPicker = true
            } label: {
                Label("Download Video on Page", systemImage: "arrow.down.circle.fill")
            }

            Button {
                vm.activeTab.refreshDetectedVideos()
            } label: {
                Label("Refresh Active Video (Skip Ad)", systemImage: "arrow.clockwise")
            }

            Button {
                showDownloadsSheet = true
            } label: {
                Label(downloadManager.activeCount > 0 ? "Downloads (\(downloadManager.activeCount) active)" : "Downloads", systemImage: "folder.fill")
            }

            Divider()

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

            Button {
                showShareSheet = true
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: vm.isMobileMode ? "iphone" : "desktopcomputer")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 28, height: 28)

                if downloadManager.activeCount > 0 {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 7, height: 7)
                        .offset(x: 1, y: 2)
                }
            }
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
